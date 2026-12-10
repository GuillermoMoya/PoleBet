# API Gateway (T2-01)

**API Gateway** (Nginx). Única entrada al sistema: la web de los jugadores y,
desde el escenario 2 del P3, también la CLI del administrador (Admin detrás del
Gateway). Es el único servicio con puertos publicados al host.

## Puertos

| Puerto | Dónde | Para qué |
| --- | --- | --- |
| **443** | host | HTTPS (TLS, escenario 1). Toda la entrada real |
| **80** | host | solo redirige a HTTPS (`301`) |
| **8080** | interno (red `borde`) | HTTP sin TLS para el SSR del Front (`GATEWAY_URL=http://gateway:8080`; en Kubernetes, `http://gateway-interno:8080`) y el healthcheck. Sin `/api/admin/`. No se publica |

## Archivos (T3-01: uno por responsabilidad)

| Archivo | Queda en | Contenido | Escenario |
| --- | --- | --- | --- |
| `nginx.conf` | `conf.d/default.conf` (nivel http) | servers, puertos y TLS | 1 (Juan Diego) |
| `rutas.conf` | `conf.d/polebet/` (dentro de los servers 443 y 8080) | rutas de los jugadores | compartido |
| `admin.conf` | `conf.d/polebet/` (solo dentro del server 443) | `/api/admin/` → Admin | 2 (Daniel) |
| `endurecimiento.conf` | `conf.d/` (nivel http) | `server_tokens off` (no revelar la versión) | 2 (Daniel) |
| `limites-zonas.conf` | `conf.d/` (nivel http) | zonas de `limit_req` / `limit_conn` | 5 (Michael) |

### Plantillas: el mismo `.conf` en Compose y en Kubernetes (P4, M1 y M2)

Los cinco archivos son plantillas de la imagen oficial de Nginx: el Dockerfile los
copia a `/etc/nginx/templates/` (`rutas` y `admin` en `polebet/`) y, al arrancar,
`envsubst` los deja en `/etc/nginx/conf.d/`. `conf.d/*.conf` no entra en
subcarpetas, así que `rutas` y `admin` solo se incluyen dentro de los servers.
Solo se sustituyen las variables `GATEWAY_*` (`NGINX_ENVSUBST_FILTER`); las de
Nginx (`$host`, `$binary_remote_addr`…) quedan igual.

| Variable | Compose (por defecto en el Dockerfile) | Kubernetes (`k8s/apps/gateway/deployment.yaml`) |
| --- | --- | --- |
| `GATEWAY_RESOLVER` | `127.0.0.11` (DNS de Docker) | `kube-dns.kube-system.svc.cluster.local` |
| `GATEWAY_SUFIJO_DNS` | vacío (`usuarios:8001`) | `.polebet.svc.cluster.local` (`usuarios.polebet.svc.cluster.local:8001`) |

El resolver de Nginx no usa los dominios de búsqueda del pod: por eso en el
cluster hace falta el nombre completo. En Kubernetes las plantillas llegan desde el
ConfigMap `gateway-nginx`, generado desde estos mismos archivos
(`k8s/apps/gateway/configmap-nginx.sh`); los `.conf` del repo siguen siendo la fuente.
Para ver cómo quedó la configuración ya procesada: `nginx -T` dentro del contenedor.

`certs/` (en `.gitignore`) lo llena `scripts/generar-certs.sh --forzar` (T3-06; en
Windows, desde Git Bash): una CA local (`ca.crt`, `ca.key`) que firma el certificado
del Gateway (`polebet.crt`, `polebet.key`; EC P-256, SAN `localhost`, `gateway`,
`gateway.polebet.svc.cluster.local`, `127.0.0.1` y las IPs de `CERT_IPS`, 365 días). Al Gateway **solo** se le montan `polebet.crt` y `polebet.key`
en `/etc/nginx/certs` (dos binds de solo lectura): `ca.key` no entra al contenedor.
Los clientes confían en `ca.crt`.

## Rutas

| Ruta pública | Destino | Sesión |
| --- | --- | --- |
| `/api/auth/` | Usuarios | no (login, logout, me) |
| `/api/registro` | Orquestador | no (registro, HU2-01) |
| `/api/ws` | Motor | protegida (WebSocket) |
| `/api/admin/` | Admin (sin el prefijo: `/api/admin/login` → `/login`) | la valida Admin (Bearer, rol admin) |
| `/api/` | Orquestador | protegida (se quita el prefijo `/api`) |
| `/` | Front | no (SPA, assets y `/mi-pagina` con SSR) |
| `/health` | — | healthcheck del propio Gateway |

`/api/admin/` gana sobre `/api/` porque Nginx elige el prefijo más largo. No
choca con `/admin`, que es una ruta de la SPA y la sirve el Front.

En las rutas protegidas de los jugadores:

- Hace `auth_request` a Usuarios (`GET /internal/auth`); sin sesión válida → 401.
- **Neutraliza** `X-User-Id`, `X-User-Rol` y `X-User-Token` en toda petición y
  reenvía solo la identidad firmada que devuelve Usuarios (`X-User-Token`), que
  el Orquestador y el Motor verifican con la llave pública (escenario 4).
- El WebSocket usa `proxy_read_timeout 1h`, así no se corta a los 60 s.

En `/api/admin/` **no** hay `auth_request`: la CLI manda
`Authorization: Bearer <token>` (no la cookie), Nginx lo reenvía tal cual y Admin
valida el token contra Usuarios en cada petición. Ver
`documentation/prototipo3/escenario-2-reverse-proxy/README.md`.

## Límites por IP (escenario 5)

Zonas en `limites-zonas.conf`, aplicadas en `rutas.conf` y `admin.conf`. Al pasar el límite
responde `429` (no el `503` por defecto) y lo deja en el log como `warn`.

| Ruta | Límite |
| --- | --- |
| `/api/auth/` | `login_req`: 10 peticiones/s, `burst=20 nodelay`; `login_conn`: 20 conexiones abiertas |
| `/api/` | `api_req`: 50 peticiones/s, `burst=100 nodelay` |
| `/api/ws` | `ws_conn`: 50 conexiones abiertas |
| `/api/admin/login` | La misma zona que `/api/auth/` (`login_req` y `login_conn`): una IP no suma más intentos repartiéndolos entre los dos logins |
| `/api/admin/` (resto) | `api_req`, igual que `/api/` |

`/api/registro` y `/` no tienen límite. Aparte, Usuarios bloquea
la cuenta tras varios fallos seguidos de contraseña (ver
`services/usuarios/README.md`). Mediciones antes/después en `resultados/`
(`PoleBet_Escenario5_Analisis_Metricas.pdf`).

## Redes

- **borde:** entrada desde el host, el Front (SSR) y la CLI.
- **gw_backend** (interna): Usuarios, Orquestador y Motor.
- **gw_admin** (interna): solo Admin.

No toca ninguna base de datos.

## Probar

```bash
curl -s --cacert services/gateway/certs/ca.crt https://localhost/health
curl -s --cacert services/gateway/certs/ca.crt https://localhost/api/admin/health
curl -sI --cacert services/gateway/certs/ca.crt https://localhost/   # Server: nginx (sin versión)
docker compose exec gateway ls /etc/nginx/certs                      # solo polebet.crt y polebet.key
```
```powershell
curl.exe -s --cacert services\gateway\certs\ca.crt https://localhost/health
curl.exe -s --cacert services\gateway\certs\ca.crt https://localhost/api/admin/health
curl.exe -sI --cacert services\gateway\certs\ca.crt https://localhost/
docker compose exec gateway ls /etc/nginx/certs
```

En Kubernetes, los manifiestos y los comandos equivalentes están en
[`k8s/apps/gateway/README.md`](../../k8s/apps/gateway/README.md). La prueba del Gateway en un k3s de un
nodo (antes del PR) está en
[`documentation/prototipo4/gateway-prueba-local.md`](../../documentation/prototipo4/gateway-prueba-local.md).

## Sesión (HU2-02)

`GET /internal/auth` de Usuarios responde `204` con `X-User-Token` (identidad
firmada con Ed25519, 60 s) además de `X-User-Id` y `X-User-Rol` (el rol sale de la
base, no del token), o `401`. El Gateway reenvía solo `X-User-Token`. El mock de `/_auth` que trae
`rutas.conf` comentado ya no hace falta.
