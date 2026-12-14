# Seguridad S2: Reverse Proxy en Kubernetes (T4-13.2)

**Dueño:** Daniel
**Patrón del P3:** Reverse Proxy
**Táctica (Bass, §11.2):** *Limit access* (resistir)
**Rama:** `p4/seguridad-s2`

En el P4 todo pasa a k3s, y el escenario 2 del P3 se tiene que seguir cumpliendo:
Admin no tiene puerto propio, solo se alcanza por el Gateway en `/api/admin/`, no
publica `/docs`, `/redoc` ni `/openapi.json`, y Nginx no dice su versión.

**El "antes" no se repite.** Es el del P3, congelado en el tag `p3-final`:
[`documentation/prototipo3/escenario-2-reverse-proxy/`](../../../prototipo3/escenario-2-reverse-proxy/README.md)
(sección 2 la vulnerabilidad, sección 4 la contramedida en Compose). Aquí va solo
el "después" en Kubernetes: cada comando, lo que se espera ver y el espacio para la
captura de cada punto de control (PC1, PC2, PC3).

## Qué cambia respecto al P3

| En Compose (P3) | En Kubernetes (P4) |
|---|---|
| Admin sin `ports:` en el compose | Service `admin` de tipo `ClusterIP` en el 8003 ([`k8s/apps/admin/service.yaml`](../../../../k8s/apps/admin/service.yaml)) |
| El Gateway publica 80 y 443 en el host | Service `gateway` de tipo `LoadBalancer` (80 y 443). El ServiceLB de k3s lo publica en el nodo con pods `svclb-gateway-*` (hostPort 80/443) en `kube-system` |
| Red `gw_admin` (`internal: true`), solo Gateway y Admin | NetworkPolicy `admin` de Tomás: ingress solo desde `app: gateway` al 8003, sobre un *default deny* ([`k8s/red/apps.yaml`](../../../../k8s/red/apps.yaml), S3) |
| El 8080 del Gateway (HTTP plano) no se publica | Va en el Service `gateway-interno`, `ClusterIP`. Si fuera en el `LoadBalancer` quedaría publicado en el nodo ([`k8s/README.md`](../../../../k8s/README.md), sección 3) |
| Certificado con SAN `localhost`, `gateway`, `127.0.0.1` | Además `gateway.polebet.svc.cluster.local` y la IP del servidor con `CERT_IPS` (PR #62, T4-13.1) |

`admin.conf` solo se incluye en el server 443 de `nginx.conf`. El server 8080
incluye `rutas.conf`, pero no `admin.conf`, así que por el 8080 no se llega a
Admin (prueba 6b).

## Antes de empezar

### Variables

```bash
export KUBECONFIG=~/.kube/config            # en el servidor, o el kubeconfig copiado
IP_SERVIDOR=<IP_SERVIDOR>                   # IP Tailscale (100.x.x.x) o de la LAN del nodo servidor
CA=services/gateway/certs/ca.crt
```
```powershell
$IP_SERVIDOR = "<IP_SERVIDOR>"
$CA = "services\gateway\certs\ca.crt"
```

Todos los `kubectl` son iguales en bash y en PowerShell. En PowerShell, `curl` se
escribe `curl.exe`. Nunca se usa `-k`: el certificado se verifica con `--cacert $CA`.

### El certificado tiene que tener la IP del servidor en el SAN

Se entra por `https://<IP_SERVIDOR>`, así que esa IP tiene que estar en el
certificado del Gateway, o `curl --cacert` falla con *"no alternative certificate
subject name matches"*. `scripts/generar-certs.sh` (PR #62) siempre incluye
`localhost`, `gateway`, `gateway.polebet.svc.cluster.local` y `127.0.0.1`, y agrega
las IPv4 de `CERT_IPS` (separadas por espacios o comas):

```bash
CERT_IPS="<IP_SERVIDOR>" scripts/generar-certs.sh --forzar
openssl x509 -in services/gateway/certs/polebet.crt -noout -ext subjectAltName
```

Lo esperado:

```
X509v3 Subject Alternative Name:
    DNS:localhost, DNS:gateway, DNS:gateway.polebet.svc.cluster.local, IP Address:127.0.0.1, IP Address:<IP_SERVIDOR>
```

`--forzar` crea una CA nueva: después hay que volver a cargar el Secret del
Gateway y repartir el `ca.crt` nuevo a quien use la CLI. Si el servidor tiene IP
Tailscale y de LAN y se va a entrar por las dos, se ponen ambas en `CERT_IPS`.

---

## Pruebas

### 1. Solo el Gateway sale del cluster

```bash
kubectl get svc -n polebet -o wide
kubectl get svc -n polebet \
  -o custom-columns='NOMBRE:.metadata.name,TIPO:.spec.type,PUERTOS:.spec.ports[*].port,EXTERNAS:.status.loadBalancer.ingress[*].ip'
kubectl get svc -A -o custom-columns='NS:.metadata.namespace,NOMBRE:.metadata.name,TIPO:.spec.type,PUERTOS:.spec.ports[*].port'
```

Filtro corto, sin nada que no sea `ClusterIP` fuera del Gateway (no debe imprimir
nada más que `gateway`):

```bash
kubectl get svc -A -o jsonpath='{range .items[?(@.spec.type!="ClusterIP")]}{.metadata.namespace}/{.metadata.name} {.spec.type} {.spec.ports[*].port}{"\n"}{end}'
```

Y que ningún pod abre puertos en el nodo, salvo los `svclb-gateway-*` del ServiceLB:

```bash
kubectl get pods -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name} hostNetwork={.spec.hostNetwork} hostPorts={.spec.containers[*].ports[*].hostPort}{"\n"}{end}' \
  | grep -E 'hostNetwork=true|hostPorts=[0-9]'
```

Lo esperado:

- En `polebet`, el único `LoadBalancer` es `gateway`, con `80,443`.
  `gateway-interno` es `ClusterIP` con `8080`. `admin` es `ClusterIP` con `8003`.
  Todos los demás son `ClusterIP` (los headless salen con `CLUSTER-IP None`).
- Ningún `NodePort` en ningún namespace.
- En `linkerd` y `linkerd-viz` todo es `ClusterIP`.
- El filtro jsonpath imprime solo `polebet/gateway LoadBalancer 80 443`.
- El filtro de pods imprime solo `kube-system/svclb-gateway-*` con `hostPorts=80 443`.
  Cualquier otro `svclb-*` u otro `hostPort` es un problema.

| PC | Captura |
|---|---|
| PC1 | `img/pc1-01-servicios.png` |
| PC2 (replicación-pagos) | [`img/pc2a-01-servicios.png`](img/pc2a-01-servicios.png) |
| PC2 (service-mesh) | [`img/pc2b-01-servicios.png`](img/pc2b-01-servicios.png) |
| PC3 | `img/pc3-01-servicios.png` |

### 2. Desde fuera del cluster, solo responden 80 y 443

Se corre **desde otra máquina** de la tailnet o de la LAN, **nunca desde el propio
servidor** (desde el servidor se ven puertos que solo escuchan en `127.0.0.1`).

```bash
for p in 80 443 8080 8003 8081 8001 8000 3000 5432 5672 15672 6379 27017; do
  timeout 3 bash -c "exec 3<>/dev/tcp/$IP_SERVIDOR/$p" 2>/dev/null && echo "$p abierto" || echo "$p cerrado"
done
```
```powershell
80,443,8080,8003,8081,8001,8000,3000,5432,5672,15672,6379,27017 | ForEach-Object {
  "$_ " + (Test-NetConnection $IP_SERVIDOR -Port $_ -WarningAction SilentlyContinue).TcpTestSucceeded
}
```

Barrido del rango NodePort y de los puertos de k3s, si hay `nmap`:

```bash
nmap -Pn -p 30000-32767 $IP_SERVIDOR
nmap -Pn -p 80,443,6443,8080,8003,10250 $IP_SERVIDOR
```
```powershell
nmap -Pn -p 30000-32767 $IP_SERVIDOR
nmap -Pn -p 80,443,6443,8080,8003,10250 $IP_SERVIDOR
```

Lo esperado:

```
80 abierto
443 abierto
8080 cerrado
8003 cerrado
... (todos los demás cerrados)

# nmap 30000-32767
All 2768 scanned ports on <IP_SERVIDOR> are in ignored states.   (closed o filtered)
```

**Límite documentado.** `6443` (API de Kubernetes) y `10250` (kubelet) aparecen
abiertos. Son de k3s, no de PoleBet, y no se pueden cerrar sin romper el cluster:
los agentes se unen por el 6443 y el API server habla con cada kubelet por el
10250. Los dos piden autenticación (certificados del cluster). El roadmap ya los
registra como limitación. Si se quiere reducir la exposición, se cierran en el
firewall del host para todo lo que no sea la tailnet (no es parte de este escenario).

| PC | Captura |
|---|---|
| PC1 | `img/pc1-02-puertos.png` |
| PC2 (replicación-pagos) | [`img/pc2a-02-puertos.png`](img/pc2a-02-puertos.png) |
| PC2 (service-mesh) | [`img/pc2b-02-puertos.png`](img/pc2b-02-puertos.png) |
| PC3 | `img/pc3-02-puertos.png` |

### 3. Admin responde solo a través del Gateway, por HTTPS verificado

```bash
curl --cacert $CA -i https://$IP_SERVIDOR/api/admin/health
curl -s https://$IP_SERVIDOR/api/admin/health; echo "exit=$?"
```
```powershell
curl.exe --cacert $CA -i "https://$IP_SERVIDOR/api/admin/health"
curl.exe -s "https://$IP_SERVIDOR/api/admin/health"; "exit=$LASTEXITCODE"
```

Lo esperado:

```
HTTP/1.1 200 OK
Server: nginx
Content-Type: application/json

{"estado":"ok","servicio":"admin"}

exit=60        <- sin la CA, curl no confía en el Gateway (correcto)
```

Si el primer `curl` da `exit=60` o `51`, el certificado no tiene la IP en el SAN
(ver "Antes de empezar").

| PC | Captura |
|---|---|
| PC1 | `img/pc1-03-admin-por-gateway.png` |
| PC2 (replicación-pagos) | [`img/pc2a-03-admin-por-gateway.png`](img/pc2a-03-admin-por-gateway.png) |
| PC2 (service-mesh) | [`img/pc2b-03-admin-por-gateway.png`](img/pc2b-03-admin-por-gateway.png) |
| PC3 | `img/pc3-03-admin-por-gateway.png` |

### 4. Login, carreras y consultas por `/api/admin/`

La clave del administrador **no se escribe**: se lee del Secret `usuarios-env`
(lo crea `scripts/k8s-secretos.sh`, T4-03) o del `.env`, y se guarda en una variable.

```bash
ADMIN_EMAIL=$(kubectl -n polebet get secret usuarios-env -o jsonpath='{.data.ADMIN_EMAIL}' | base64 -d)
ADMIN_PASSWORD=$(kubectl -n polebet get secret usuarios-env -o jsonpath='{.data.ADMIN_PASSWORD}' | base64 -d)
# o, si se creó desde el .env:  set -a; . ./.env; set +a

TOKEN=$(curl -s --cacert $CA -X POST https://$IP_SERVIDOR/api/admin/login \
  -H 'Content-Type: application/json' \
  -d "{\"email\":\"$ADMIN_EMAIL\",\"password\":\"$ADMIN_PASSWORD\"}" \
  | python3 -c 'import sys,json; print(json.load(sys.stdin)["token"])')
curl -s --cacert $CA -w '  -> %{http_code}\n' https://$IP_SERVIDOR/api/admin/carreras -H "Authorization: Bearer $TOKEN"
curl -s --cacert $CA -w '  -> %{http_code}\n' -X POST https://$IP_SERVIDOR/api/admin/consultas \
  -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"query":"resumen_financiero","params":{}}'
```
```powershell
$b64 = kubectl -n polebet get secret usuarios-env -o jsonpath='{.data.ADMIN_EMAIL}'
$ADMIN_EMAIL = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
$b64 = kubectl -n polebet get secret usuarios-env -o jsonpath='{.data.ADMIN_PASSWORD}'
$ADMIN_PASSWORD = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))

$cuerpo = @{ email = $ADMIN_EMAIL; password = $ADMIN_PASSWORD } | ConvertTo-Json -Compress
$R = $cuerpo | curl.exe -s --cacert $CA -X POST "https://$IP_SERVIDOR/api/admin/login" `
  -H "Content-Type: application/json" --data-binary '@-'
$TOKEN = ($R | ConvertFrom-Json).token
curl.exe -s --cacert $CA "https://$IP_SERVIDOR/api/admin/carreras" -H "Authorization: Bearer $TOKEN"
'{"query":"resumen_financiero","params":{}}' | curl.exe -s --cacert $CA -X POST `
  "https://$IP_SERVIDOR/api/admin/consultas" -H "Authorization: Bearer $TOKEN" `
  -H "Content-Type: application/json" --data-binary '@-'
```

(En PowerShell, `base64 -d` no existe y las comillas de JSON se rompen al pasarlas
a `curl.exe`; por eso se decodifica con .NET y el cuerpo va por la entrada estándar.)

Lo esperado (como la 4.3 del P3):

```
{"status":"ok","carreras":[...]}  -> 200
{"status":"ok","tipo":"resumen_financiero",...,"data":{...}}  -> 200
```

El 200 de `/consultas` confirma la ruta completa: Gateway → Admin → Broker →
Ingestor/Pagos, ahora entre pods.

| PC | Captura (sin el token completo) |
|---|---|
| PC1 | `img/pc1-04-login-consultas.png` |
| PC2 (replicación-pagos) | [`img/pc2a-04-login-consultas.png`](img/pc2a-04-login-consultas.png) |
| PC2 (service-mesh) | [`img/pc2b-04-login-consultas.png`](img/pc2b-04-login-consultas.png) |
| PC3 | `img/pc3-04-login-consultas.png` |

### 5. Sin mapa de la API y sin versión de Nginx

```bash
for p in docs redoc openapi.json; do
  curl -s --cacert $CA -o /dev/null -w "$p %{http_code}\n" https://$IP_SERVIDOR/api/admin/$p
done
curl -sI --cacert $CA https://$IP_SERVIDOR/ | grep -iE '^(HTTP|server)'
curl -sI http://$IP_SERVIDOR/ | grep -iE '^(HTTP|server|location)'
```
```powershell
"docs","redoc","openapi.json" | ForEach-Object {
  curl.exe -s --cacert $CA -o NUL -w "$_ %{http_code}`n" "https://$IP_SERVIDOR/api/admin/$_"
}
curl.exe -sI --cacert $CA "https://$IP_SERVIDOR/" | Select-String "^(HTTP|server)"
curl.exe -sI "http://$IP_SERVIDOR/" | Select-String "^(HTTP|server|location)"
```

Lo esperado:

```
docs 404
redoc 404
openapi.json 404

HTTP/1.1 200 OK
Server: nginx

HTTP/1.1 301 Moved Permanently
Server: nginx
Location: https://<IP_SERVIDOR>/
```

**Si sale `Server: nginx/1.27.x`**, el ConfigMap de Nginx del Gateway tapó
`endurecimiento.conf`. La imagen lo trae en `/etc/nginx/conf.d/` (lo copia el
`Dockerfile`), y un ConfigMap montado sobre todo `conf.d/` lo borra. El arreglo es
que el ConfigMap incluya también `endurecimiento.conf`, o que cada archivo se monte
con `subPath`. Lo coordina Daniel con Guillermo (dueño de `k8s/apps/gateway/`).
Para confirmarlo dentro del pod:

```bash
kubectl -n polebet exec deploy/gateway -- nginx -T 2>/dev/null | grep -n server_tokens
```

Lo esperado: `server_tokens off;`.

| PC | Captura |
|---|---|
| PC1 | `img/pc1-05-sin-docs-sin-version.png` |
| PC2 (replicación-pagos) | [`img/pc2a-05-sin-docs-sin-version.png`](img/pc2a-05-sin-docs-sin-version.png) |
| PC2 (service-mesh) | [`img/pc2b-05-sin-docs-sin-version.png`](img/pc2b-05-sin-docs-sin-version.png) |
| PC3 | `img/pc3-05-sin-docs-sin-version.png` |

### 6. Admin no es alcanzable desde un pod cualquiera

En Compose, Admin solo compartía la red `gw_admin` con el Gateway. En Kubernetes
cualquier pod resuelve `admin` por DNS; lo que corta la conexión es la NetworkPolicy
`admin` del S3 de Tomás (ingress solo desde `app: gateway` al 8003, sobre
`default-deny-ingress`). Esta prueba se cruza con
[S3, Network Segmentation](../s3-segmentacion/README.md): allí está la matriz completa.

**6a. Desde un pod que no es el Gateway, timeout; desde el Gateway, responde:**

```bash
kubectl -n polebet exec deploy/front   -- wget -T 3 -qO- admin:8003/health; echo "exit=$?"
kubectl -n polebet exec deploy/gateway -- wget -T 3 -qO- admin:8003/health; echo "exit=$?"
```

Lo esperado:

```
wget: download timed out
command terminated with exit code 1
exit=1

{"estado":"ok","servicio":"admin"}
exit=0
```

Como en el S3, el bloqueo se ve como **timeout** y no como `bad address`: CoreDNS
resuelve el nombre y es la política la que descarta la conexión.

**6b. Por el 8080 interno del Gateway tampoco se llega a Admin:**

```bash
kubectl -n polebet exec deploy/front -- wget -T 3 -S -qO- gateway-interno:8080/api/admin/health; echo "exit=$?"
```

Lo esperado: **nunca** `{"estado":"ok","servicio":"admin"}`. El server 8080 no
incluye `admin.conf`, así que `/api/admin/health` cae en el `location /api/` de
`rutas.conf`, que exige sesión de jugador (`auth_request`) y va al Orquestador:
`HTTP/1.1 401 Unauthorized` (wget sale con `exit=1`). Así el HTTP plano interno no
sirve como atajo a Admin.

Criterio: lo que importa es que **no** aparezca `{"servicio":"admin"}` ni ninguna
otra respuesta de Admin. Un 401, o un 404 del Orquestador, también cuentan como OK.

| PC | Captura |
|---|---|
| PC1 | `img/pc1-06-admin-desde-pods.png` |
| PC2 (replicación-pagos) | `img/pc2a-06-admin-desde-pods.png` |
| PC2 (service-mesh) | [`img/pc2b-06-admin-desde-pods.png`](img/pc2b-06-admin-desde-pods.png) |
| PC3 | `img/pc3-06-admin-desde-pods.png` |

### 7. La CLI funciona solo por el Gateway

La CLI no se despliega en el cluster (contrato, sección 2): se corre en una máquina
del equipo contra el Gateway. Detalles en [`services/cli/README.md`](../../../../services/cli/README.md).

```bash
cd services/cli
POLEBET_ADMIN_URL=https://$IP_SERVIDOR/api/admin \
POLEBET_CA_CERT=../gateway/certs/ca.crt \
  cargo run --release
```
```powershell
cd services\cli
$env:POLEBET_ADMIN_URL = "https://$IP_SERVIDOR/api/admin"
$env:POLEBET_CA_CERT = "..\gateway\certs\ca.crt"
cargo run --release
```

Lo esperado: la pantalla de login muestra `Admin: https://<IP_SERVIDOR>/api/admin`,
el login entra y el panel "Resumen financiero" carga. Contraprueba: con
`POLEBET_ADMIN_URL=http://<IP_SERVIDOR>:8003` la CLI no conecta (no hay puerto), y
sin `POLEBET_CA_CERT` rechaza el certificado (*«… no es de una CA de confianza»*).

| PC | Captura |
|---|---|
| PC1 | `img/pc1-07-cli.png` |
| PC3 | `img/pc3-07-cli.png` |

### 8. Después del merge de la malla (PC2 de `p4/service-mesh` y PC3)

Linkerd agrega un sidecar a Admin, pero el Gateway queda **sin** sidecar (es el
borde: termina el TLS del cliente y tiene que ver la IP real). Los puertos del
proxy (4143, 4191) son del contenedor `linkerd-proxy`, no de un Service, así que no
abren nada hacia fuera.

```bash
kubectl -n polebet get pods -l 'app in (gateway,admin)' \
  -o custom-columns='POD:.metadata.name,CONTENEDORES:.spec.containers[*].name'
kubectl get svc -n polebet -o custom-columns='NOMBRE:.metadata.name,TIPO:.spec.type,PUERTOS:.spec.ports[*].port' > svc-despues-malla.txt
diff svc-pc1.txt svc-despues-malla.txt && echo "Services sin cambios"
kubectl get svc -n linkerd-viz -o custom-columns='NOMBRE:.metadata.name,TIPO:.spec.type'
linkerd viz dashboard &      # o: kubectl -n linkerd-viz port-forward svc/web 8084
```

(`svc-pc1.txt` es la salida del mismo `custom-columns` guardada en el PC1.)

Lo esperado:

```
POD                CONTENEDORES
admin-xxxxx        admin,linkerd-proxy
gateway-xxxxx      gateway

Services sin cambios

NOMBRE         TIPO
metrics-api    ClusterIP
prometheus     ClusterIP
tap            ClusterIP
tap-injector   ClusterIP
web            ClusterIP
```

El dashboard de Viz solo se abre con `port-forward`, que escucha en `127.0.0.1` de
quien lo corre; nunca con `--address 0.0.0.0` ni con un Service `NodePort`. Después
de esto se repiten las pruebas 1, 2, 3 y 6: tienen que salir iguales.

| PC | Captura |
|---|---|
| PC2 (service-mesh) | [`img/pc2b-08-malla.png`](img/pc2b-08-malla.png) |
| PC3 | `img/pc3-08-malla.png` |

---

## Pendientes del Gateway (revisar en PC1)

Los manifiestos del Gateway (`k8s/apps/gateway/`, T4-04g, Guillermo) todavía no
existen en ninguna rama. No se supone cómo serán; en el PC1 se revisa:

| Qué | Comando | Lo esperado |
|---|---|---|
| Service `gateway` | `kubectl -n polebet get svc gateway -o yaml` | `type: LoadBalancer`, solo puertos 80 y 443, `externalTrafficPolicy: Local` |
| Service `gateway-interno` | `kubectl -n polebet get svc gateway-interno -o yaml` | `type: ClusterIP`, puerto 8080 |
| El ConfigMap no tapa `endurecimiento.conf` | prueba 5 (`curl -sI` por 443 y 80) y `nginx -T \| grep server_tokens` | `Server: nginx` sin versión; `server_tokens off;` |
| La llave de la CA no entra al Gateway | `kubectl -n polebet exec deploy/gateway -- ls /etc/nginx/certs` | Solo `polebet.crt` y `polebet.key` (nunca `ca.key` ni `ca.crt`) |
| Sin `hostPort` ni `hostNetwork` en el pod del Gateway | filtro de pods de la prueba 1 | Solo los `svclb-gateway-*` de `kube-system` |

## Prueba local (antes del PC1)

En [`prueba-local/`](prueba-local/README.md) están las salidas de lo que se pudo
comprobar en el k3s de una laptop con los manifiestos de `main` (`7eaafb9`), sin
modificarlos. **No es un punto de control oficial.** Faltaron los manifiestos del
Gateway (T4-04g) y `scripts/k8s-secretos.sh` (T4-03), así que solo se comprobó la
prueba 1 sobre los manifiestos (todo `ClusterIP`, sin `hostPort` ni `hostNetwork`) y
que en el cluster vivo `linkerd` y `linkerd-viz` no exponen nada. Las demás
pruebas quedan listas para el PC1.

## Resultado en el cluster del equipo (13 dic, con Linkerd instalado)

| Prueba | Resultado | Captura |
|---|---|---|
| 1. Solo el Gateway sale del cluster | Único `LoadBalancer`: `polebet/gateway` (80 y 443, `externalTrafficPolicy: Local`). Ningún `NodePort`. Solo los `svclb-gateway-*` tienen `hostPort` (80 y 443). `gateway-interno` es `ClusterIP` 8080. Los Services de `linkerd-viz` son `ClusterIP` | `pc2b-01` |
| 2. Desde fuera solo responden 80 y 443 | Desde otra máquina de la tailnet: 80 y 443 abiertos y el resto cerrado (8080, 8003, 8081, 8001, 8000, 3000, 5432, 5672, 15672, 6379, 27017). Abiertos además 6443 y 10250 (k3s, límite documentado) | `pc2b-02` |
| 3. Admin por el Gateway | `GET /api/admin/health` por `https://100.77.200.64` con `--cacert` da 200; sin la CA, `curl` da exit 60 | `pc2b-03` |
| 4. Login, carreras y consultas | Login con la clave del Secret `usuarios-env`; `carreras` 200 y `resumen_financiero` 200 | `pc2b-04` |
| 5. Sin mapa de la API ni versión | `docs`, `redoc` y `openapi.json` dan 404; `Server: nginx` sin versión; 80 redirige con 301; `server_tokens off;` en `nginx -T` | `pc2b-05` |
| 6. Admin no alcanzable desde un pod | `front` no llega a `admin:8003` (timeout, `exit=1`); el Gateway sí (200); por `gateway-interno:8080/api/admin/health` da 401 | `pc2b-06` |
| 7. La CLI solo por el Gateway | La CLI entra por `https://100.77.200.64/api/admin` con la CA y carga el resumen financiero; un jugador es rechazado | `pc2b-07` |
| 8. Después de la malla | Admin con `linkerd-init` y `linkerd-proxy`; el Gateway sin sidecar; los Services no cambian | `pc2b-08` |

**Pendientes del Gateway (revisados en vivo):** el Service `gateway` es `LoadBalancer` con solo 80 y 443 y `externalTrafficPolicy: Local`;
`gateway-interno` es `ClusterIP` 8080; `endurecimiento.conf` sí entra (`server_tokens off;`); en `/etc/nginx/certs` solo hay `polebet.crt` y
`polebet.key` (nunca `ca.key` ni `ca.crt`); el pod del Gateway no tiene `hostNetwork` ni `hostPort`.

**Contraejemplos del roadmap revisados:** ningún otro Service `NodePort` o `LoadBalancer`; el 8080 del Gateway no está publicado; el dashboard
de Linkerd Viz solo se abrió con `port-forward` local y se cerró; el 6443 de k3s queda abierto en la tailnet (límite documentado).

## Estado de las capturas (13 dic, cluster k3s del equipo)

- **PC2 (service-mesh):** `pc2b-01` a `pc2b-06` y `pc2b-08`, corridas contra el cluster con Linkerd instalado. Las pruebas
  3, 4 y 5 usan la CA nueva (`ca.crt` que regeneró Tomás, con la IP del servidor en el SAN) y entran directo por
  `https://100.77.200.64`. `pc2b-07` (CLI) sale de la prueba en vivo de la propia CLI
  (`cargo test --test en_vivo -- --ignored --nocapture`, en `services/cli`) con `POLEBET_ADMIN_URL` y `POLEBET_CA_CERT` apuntando
  al Gateway: entra el admin y carga el panel «Resumen financiero», y una cuenta de jugador es rechazada. Son las pantallas
  de la CLI dibujadas por la prueba, no la CLI interactiva.
  En `pc2b-08` el `linkerd-proxy` de Admin aparece como `initContainer` (sidecar nativo), no en la columna de
  contenedores; el Gateway no lleva sidecar y los `Services` no cambian.
- **PC2 (replicación-pagos):** `pc2a-01` a `pc2a-05`, dibujadas de la salida guardada de la corrida anterior a instalar
  Linkerd (21:36), con la CA y el certificado anteriores, así que usan `--resolve localhost:443:<IP>` porque el SAN no
  tenía la IP. Falta `pc2a-06`.
- **PC1 y PC3** no se tomaron: el cluster se montó una sola vez, con todo lo de `main`, y no hay un estado distinto para
  cada punto de control.
- Todas son imágenes dibujadas a partir de la salida real de cada comando; no son capturas de pantalla.
- Contraejemplos revisados: el único Service que no es `ClusterIP` es `gateway` (80 y 443); el 8080 está en
  `gateway-interno`; todos los Services de `linkerd-viz` son `ClusterIP`; el 6443 y el 10250 de k3s responden en la
  tailnet (límite ya documentado).

## Cuándo se corre

| Punto de control | Cuándo | Pruebas |
|---|---|---|
| PC1 | Después de la tanda 1 (`p4/k8s-base`, `p4/k8s-apps` con el Gateway, `p4/k8s-pagos`), jue 10 | 1 a 7 y la tabla de pendientes del Gateway |
| PC2 | Después de `p4/replicacion-pagos` y después de `p4/service-mesh` (roadmap) | 1, 2, 3, 5 y 6; después de `p4/service-mesh`, también la 8 |
| PC3 | Sáb 12, con todo mergeado. Es la evidencia que va al documento | 1 a 8 |

## Qué cambia en las vistas

- **Vista de componentes y conectores:** sin cambios. Admin sigue detrás del
  Gateway en `/api/admin/` y la CLI es un cliente externo más, por HTTPS.
- **Vista de despliegue:** el Gateway es el único Service `LoadBalancer` (80 y 443,
  publicados por el ServiceLB de k3s en el nodo servidor). Admin es un Service
  `ClusterIP` (8003), y la NetworkPolicy `admin` reemplaza la red `gw_admin` del
  Compose. El 8080 del Gateway queda en `gateway-interno` (`ClusterIP`).
