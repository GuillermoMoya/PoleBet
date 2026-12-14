# Seguridad S5: Rate Limiting en Kubernetes (T4-13.5)

**Dueño:** Michael
**Patrón del P3:** Rate Limiting
**Tácticas (Bass, §11.2):** *Limit access* en el Gateway y *Restrict login* (bloqueo progresivo) en Usuarios

En el P4 todo pasa a k3s, y el escenario 5 del P3 se tiene que seguir cumpliendo: una ráfaga de intentos de login
contra el sistema recibe 429 en el Gateway sin llegar a Usuarios, y una cuenta con varios fallos seguidos queda
bloqueada un tiempo.

**El "antes" no se repite.** Es el del P3, congelado en el tag `p3-final`: sección 4.1, "Escenario 5 — Rate
Limiting", de `p3_2e.pdf`, con los resultados en [`resultados/fuerza-bruta-antes.json`](../../../../resultados/fuerza-bruta-antes.json)
(sin límite) y [`resultados/fuerza-bruta-despues.json`](../../../../resultados/fuerza-bruta-despues.json) (con
límite, en Compose). Aquí va el "después" en Kubernetes.

## Qué cambia respecto al P3

| En Compose (P3) | En Kubernetes (P4) |
|---|---|
| Se entra por `https://localhost` | Se entra por `https://<IP_SERVIDOR>` (aquí `https://100.77.200.64`, el nodo `jarvis` por Tailscale) |
| Los límites viven en `services/gateway/limites-zonas.conf` y `rutas.conf`, montados en el contenedor | Los mismos archivos, sin cambios, llegan al Gateway por el ConfigMap `gateway-nginx`, que se genera desde el repo con `k8s/apps/gateway/configmap-nginx.sh` |
| El Gateway ve la IP del cliente directamente | El Service `gateway` es `LoadBalancer` con `externalTrafficPolicy: Local` (`k8s/apps/gateway/service.yaml`). Sin eso, el Gateway vería la IP del nodo y todos los clientes compartirían un solo contador: un atacante bloquearía a todos |
| Un Gateway | Un Gateway (1 réplica, fijado al servidor). Con varias réplicas, cada una llevaría su propio contador y el límite real se multiplicaría |
| El bloqueo progresivo en Usuarios, sobre PG Usuarios | Igual: el contador de fallos está en la base, no en memoria, así que no depende del pod |

Límites vigentes (iguales a los del P3):

| Ruta | Límite por IP | Ráfaga | Otros |
|---|---|---|---|
| Login (`/api/auth/login`) | `login_req`: 10 r/s | `burst=20 nodelay` | `login_conn`: 20 conexiones |
| Resto de `/api/` | `api_req`: 50 r/s | `burst=100 nodelay` | |
| WebSocket (`/api/ws`) | | | `ws_conn`: 50 conexiones |

Bloqueo progresivo en Usuarios (`services/usuarios/app/services/auth.py`): los primeros 3 fallos seguidos no
bloquean; desde el 4.º, la cuenta queda bloqueada 30 s, luego 120 s y luego 300 s.

## El límite se subió para el D1 y se restauró

Para la prueba de carga del D1 ([`../../d1-load-balancer/`](../../d1-load-balancer/README.md)) se subió
temporalmente la zona `api_req` de 50 a 5000 r/s y el `burst` de `/api/` de 100 a 5000, porque toda la carga de k6
sale de una sola IP. Al terminar se devolvieron los dos `.conf` a los valores del repo y se aplicaron al cluster:

```bash
git diff services/gateway/            # vacío: los .conf quedan iguales al repo
k8s/apps/gateway/configmap-nginx.sh
kubectl -n polebet rollout restart deploy/gateway
kubectl -n polebet rollout status deploy/gateway
kubectl get configmap gateway-nginx -n polebet -o yaml | grep -E 'rate=|burst='
```

Las pruebas de abajo se hicieron después de esa restauración, con el sistema completo en el cluster (D1, C1 con
Pagos en 3 réplicas y D2 con Linkerd).

## Prueba 1: fuerza bruta contra el login

20 atacantes probando contraseñas al azar durante 30 s, con el mismo script del P3:

```bash
BASE_URL=https://100.77.200.64 VUS=20 k6 run --insecure-skip-tls-verify \
  --summary-export=documentation/prototipo4/seguridad/s5-rate-limiting/fuerza-bruta.json scripts/fuerza_bruta.js
kubectl logs deploy/gateway -n polebet | grep -oE 'auth/login[^"]*" [0-9]{3}' | awk '{print $NF}' | sort | uniq -c
```

**Esperado:** casi todas las respuestas son 429, dadas por el Gateway en pocos milisegundos.

| | P3 antes (sin límite) | P3 después (Compose) | **P4 (Kubernetes)** |
|---|---|---|---|
| Intentos en 30 s | 772 | 55 752 | **75 110** |
| Intentos por segundo | 25 | 1 843 | **2 472** |
| p95 | 1 147 ms | 13,6 ms | **10,1 ms** |
| Errores | 0 % | 0 % | **0 %** |

Códigos de respuesta del login en el log del Gateway ([`fuerza-bruta-codigos.txt`](fuerza-bruta-codigos.txt)):

| Código | Cantidad | % |
|---|---|---|
| 429 (frenado en el Gateway) | 45 125 | 99,6 % |
| 401 (llegó a Usuarios, contraseña incorrecta) | 178 | 0,4 % |

- **Sin límite**, cada intento llegaba a Usuarios, que verifica la contraseña con hash: unos 25 intentos por
  segundo y más de 1 s por respuesta.
- **Con límite**, el Gateway responde 429 en ~10 ms sin molestar a Usuarios. Por eso el atacante "hace" más
  peticiones, pero casi todas se rechazan en la puerta. Con 10 r/s y una ráfaga de 20, en 30 s pueden llegar a
  Usuarios como mucho unos 320 intentos.
- El resultado en Kubernetes es igual o mejor que en Compose: **el escenario se sigue cumpliendo**.
- El log del Gateway registró 45 303 respuestas, menos que las 75 110 de k6: Kubernetes rota el log de cada
  contenedor (unos 10 MB), y las primeras líneas se perdieron. El porcentaje sigue siendo representativo.

![Fuerza bruta: P3 frente a P4](img/fuerza-bruta-comparacion.png)

![Resumen de k6 y conteo de códigos](img/fuerza-bruta-k6.png)

## Prueba 2: bloqueo progresivo del login

Una cuenta real, intentos con contraseña incorrecta, uno por segundo (más lento que el límite del Gateway, para que
lo que se vea sea el bloqueo de Usuarios):

```bash
curl -sk -X POST https://100.77.200.64/api/registro -H 'Content-Type: application/json' \
  -d '{"nombre":"Prueba S5","email":"s5@prueba.com","contrasena":"clave-correcta-123"}'; echo
for i in 1 2 3 4 5 6 7 8; do
  curl -sk -o /dev/null -w "intento $i -> %{http_code}\n" -X POST https://100.77.200.64/api/auth/login \
    -H 'Content-Type: application/json' -d '{"email":"s5@prueba.com","password":"mala"}'
  sleep 1
done
curl -sk -X POST https://100.77.200.64/api/auth/login -H 'Content-Type: application/json' \
  -d '{"email":"s5@prueba.com","password":"mala"}'; echo
```

**Esperado:** 401 en los primeros fallos y 429 cuando la cuenta queda bloqueada.

Resultado ([`bloqueo-progresivo.txt`](bloqueo-progresivo.txt)):

```
intento 1 -> 401
intento 2 -> 401
intento 3 -> 401
intento 4 -> 401
intento 5 -> 429
intento 6 -> 429
intento 7 -> 429
intento 8 -> 429
{"detail":"Demasiados intentos fallidos. Intenta de nuevo en 22 segundos"}
```

Los tres primeros fallos son libres; el 4.º todavía responde 401 pero deja la cuenta bloqueada 30 s; desde el 5.º
la respuesta es 429 con el tiempo que falta. **El bloqueo progresivo sigue funcionando en Kubernetes.**

## Prueba 3: el Gateway ve la IP real del cliente

```bash
kubectl logs deploy/gateway -n polebet --since=1m | grep 'auth/login' | tail -3
```

Resultado ([`ip-real-gateway.txt`](ip-real-gateway.txt)):

```
100.82.122.92 - [14/Dec/2026:16:32:18 +0000] "POST /api/auth/login HTTP/1.1" 429 10.43.14.58:8001
100.82.122.92 - [14/Dec/2026:16:32:19 +0000] "POST /api/auth/login HTTP/1.1" 429 10.43.14.58:8001
100.82.122.92 - [14/Dec/2026:16:32:21 +0000] "POST /api/auth/login HTTP/1.1" 429 10.43.14.58:8001
```

- La primera columna (`$remote_addr`) es **`100.82.122.92`**, la IP de Tailscale del laptop que hizo la prueba, y
  no una IP interna del cluster (`10.42.x.x`). Cada cliente tiene su propio contador: `externalTrafficPolicy:
  Local` funciona.
- La última columna (`$upstream_addr`) es `10.43.14.58:8001`, el Service de Usuarios. Estos 429 los dio Usuarios
  (bloqueo de la cuenta), no el límite del Gateway, que responde sin pasar la petición a ningún servicio. Las dos
  capas del escenario funcionan por separado.

## Puntos de control

| Punto | Estado |
|---|---|
| PC1 (tanda 1) | Cubierto por estas mismas pruebas sobre el sistema completo |
| PC2 (después de `p4/load-balancer`) | El límite se subió para el D1 y se restauró; `git diff` vacío y ConfigMap verificado |
| PC3 (después de `p4/service-mesh`) | Pruebas 1, 2 y 3 de este README, con Linkerd en el cluster: **se cumple** |

## Limitaciones

- El Gateway tiene 1 réplica fijada al nodo servidor: es punto único de falla (documentado con el control plane en
  el C3). Con más réplicas, cada una tendría su propio contador.
- El límite es por IP: jugadores legítimos detrás de una misma IP (una universidad) comparten contador. Por eso los
  límites de `/api/` y del WebSocket son holgados.
- El log del Gateway se rota a los ~10 MB, así que bajo un ataque largo `kubectl logs` no muestra todo.
