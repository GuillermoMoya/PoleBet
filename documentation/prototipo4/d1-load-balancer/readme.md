# D1 — Load Balancer (Desempeño)

Dueño: Michael. Rama: `p4/load-balancer` (mergeada en `main`, PR #72).
Prueba de carga con `scripts/carga_d1.js` (k6), desde un laptop por Tailscale contra el Gateway del cluster
(`https://100.77.200.64`).

## Escenario

| Parte | Valor |
|---|---|
| Fuente | Jugadores de PoleBet (simulados con k6 desde un laptop por Tailscale) |
| Estímulo | Carga creciente de 50, 100, 200 y 400 usuarios virtuales, 30 s por nivel, que consultan billetera, calendario de eventos y mercados, y apuestan |
| Artefacto | El Gateway (Nginx) y el Orquestador, que atiende todo `/api/` |
| Entorno | Operación normal en el cluster k3s del equipo, namespace `polebet`, con Pagos en 3 réplicas (C1) y Linkerd (D2) |
| Respuesta | El Gateway reparte las peticiones entre las réplicas del Orquestador con `least_conn`; si una réplica cae, sigue atendiendo con las demás |
| Medida | Reparto de peticiones y de CPU entre réplicas; peticiones por segundo, p95 y tasa de errores por nivel, comparados con 1 réplica; peticiones fallidas cuando se borra una réplica a mitad de la prueba |

## Problema

Cada servicio corría en un solo contenedor, y el `container_name` fijo del compose impedía crear réplicas
(`docker compose up --scale orquestador=3` fallaba). El Gateway mandaba todo `/api/` a una sola instancia del
Orquestador con `proxy_pass` por variable, y con variable Nginx no permite elegir algoritmo de balanceo. La
capacidad de entrada al sistema era la de un solo proceso, y si ese proceso caía, se caía toda la API.

## Táctica

**Maintain Multiple Copies of Computations** (Manage Resources, Bass): varias réplicas del Orquestador atienden
a la vez, y un balanceador decide cuál recibe cada petición.

## Patrón

**Load Balancer** (Laboratorio 7): Nginx del Gateway con un `upstream` por servicio, apuntando a un Service
headless de Kubernetes, que devuelve una IP por pod. Se usa el balanceador del Gateway y no el Service de
Kubernetes porque el Service reparte por conexión (capa 4) y no deja elegir algoritmo; Nginx reparte por
petición.

**Por qué `least_conn`:** las peticiones de PoleBet no cuestan lo mismo (una apuesta pasa por Motor y Pagos; una
consulta de eventos es más liviana). `least_conn` manda cada petición a la réplica con menos conexiones abiertas,
así una réplica ocupada con peticiones lentas no recibe más. `ip_hash` no sirve aquí: toda la carga de una misma
IP (por ejemplo, una red de universidad o el generador de k6) cae en una sola réplica.

## Implementación

`services/gateway/nginx.conf`:

```nginx
log_format con_instancia '$remote_addr - [$time_local] "$request" $status $upstream_addr';

upstream orquestador_pool {
    zone orquestador_pool_zone 64k;
    resolver ${GATEWAY_RESOLVER} valid=10s;
    least_conn;
    server orquestador-headless${GATEWAY_SUFIJO_DNS}:8081 resolve;
}

upstream front_pool {
    zone front_pool_zone 64k;
    resolver ${GATEWAY_RESOLVER} valid=10s;
    least_conn;
    server front-headless${GATEWAY_SUFIJO_DNS}:3000 resolve;
}
```

- `resolve` hace que Nginx vuelva a resolver el Service headless cada 10 s, así que las réplicas nuevas entran
  solas y las que se borran salen solas, sin reiniciar el Gateway. `zone` es la memoria compartida que `resolve`
  necesita.
- `rutas.conf`: `/api/` y `/api/ws` pasan de `proxy_pass $orquestador` a `proxy_pass http://orquestador_pool`, y
  `/` a `front_pool`.
- `docker-compose.yml`: se quitó el `container_name` del Orquestador y del Front para poder escalarlos.
- La configuración de Nginx llega al cluster por el ConfigMap `gateway-nginx`
  (`k8s/apps/gateway/configmap-nginx.sh`), así que el límite del S5 se pudo subir y restaurar sin publicar otra
  imagen.

## Cómo se midió

1. Rate limit del S5 subido temporalmente (`api_req` de 50 a 5000 r/s, `burst` de `/api/` de 100 a 5000), porque
   toda la carga de k6 sale de una sola IP y el límite habría respondido 429 antes de saturar el Orquestador. Se
   comprobó que no hubo ningún 429 en las corridas. Al terminar se restauró y se repitió la evidencia del S5
   ([`../seguridad/s5-rate-limiting/`](../seguridad/s5-rate-limiting/README.md)).
2. **Antes:** `kubectl scale deployment orquestador -n polebet --replicas=1`.
3. **Después:** `kubectl scale deployment orquestador -n polebet --replicas=3`.
4. En los dos casos, la misma serie desde el mismo laptop:

```bash
for VUS in 50 100 200 400; do
  BASE_URL=https://100.77.200.64 VUS=$VUS DURATION=30s k6 run --insecure-skip-tls-verify \
    --summary-export=<antes|despues>/k6/$VUS.json scripts/carga_d1.js
  sleep 10
done
```

5. `kubectl get pods -o wide -l app=orquestador` antes de cada serie, y `kubectl top pod -n polebet` durante la
   carga.

Prueba de humo previa (1 usuario, 15 s): 100 % de checks, 0 errores y mediana de 25 ms. Es la línea base sin carga.

## Evidencia antes (1 réplica)

`kubectl get pods -n polebet -l app=orquestador`: una sola réplica `Running` (`orquestador-…-gwrhs`, nodo
`jarvis`). El pod en `Terminating` está en el nodo `kali` (`NotReady`) y no recibe tráfico.

![Pods con 1 réplica](antes/capturas/pods-1-replica.png)

| Usuarios | Peticiones | req/s | Mediana | p95 total | p95 billetera | p95 eventos | p95 apuesta | Fallos |
|---|---|---|---|---|---|---|---|---|
| 50 | 3685 | 117 | 56 ms | 188 ms | 229 ms | 160 ms | 232 ms | 0 % |
| 100 | 7309 | 230 | 53 ms | 282 ms | 222 ms | 291 ms | 330 ms | 0 % |
| 200 | 9784 | 303 | 280 ms | 437 ms | 362 ms | 449 ms | 642 ms | 0 % |
| 400 | 10000 | 299 | 926 ms | 1187 ms | 1085 ms | 1137 ms | 1311 ms | 0 % |

Resultados en [`antes/k6/`](antes/k6/).

`kubectl top pod` bajo carga: la única réplica del Orquestador en **510 m** de CPU.

![kubectl top con 1 réplica](antes/capturas/top-1-replica.png)

## Evidencia después (3 réplicas, `least_conn`)

`kubectl get pods -n polebet -l app=orquestador -o wide`:

| Réplica | IP | Nodo |
|---|---|---|
| `gwrhs` | 10.42.0.69 | jarvis |
| `hcpsx` | 10.42.0.75 | jarvis |
| `n5gp9` | 10.42.2.27 | cosqmint-desktop |

![Pods con 3 réplicas](despues/capturas/pods-3-replicas.png)

Un cuarto pod (`95ndh`) aparece en `Terminating`: estaba en el nodo `kali`, que está `NotReady`, y Kubernetes no
puede confirmar su apagado. No cuenta como réplica ni recibe tráfico.

| Usuarios | Peticiones | req/s | Mediana | p95 total | p95 billetera | p95 eventos | p95 apuesta | Fallos |
|---|---|---|---|---|---|---|---|---|
| 50 | 3820 | 120 | 45 ms | 196 ms | 216 ms | 158 ms | 240 ms | 0 % |
| 100 | 7603 | 239 | 46 ms | 187 ms | 147 ms | 180 ms | 262 ms | 0 % |
| 200 | 9943 | 309 | 263 ms | 427 ms | 373 ms | 446 ms | 678 ms | 0 % |
| 400 | 9337 | 277 | 1011 ms | 1308 ms | 1286 ms | 1309 ms | 1323 ms | 0,07 % (7) |

Resultados en [`despues/k6/`](despues/k6/).

![Curva de rendimiento](img/curva-rendimiento.png)

![p95 por operación](img/p95-por-operacion.png)

### Reparto entre réplicas

`kubectl top pod` bajo carga: las tres réplicas trabajan casi
lo mismo (108, 151 y 121 m), y entre las tres suman menos que la réplica sola del antes.

![kubectl top con 3 réplicas](despues/capturas/top-3-replicas.png)

![CPU por réplica del Orquestador](img/cpu-orquestador.png)

**Peticiones por réplica.** El Gateway registra en su log la réplica que atendió cada petición
(`$upstream_addr`). Contando las del Orquestador durante la serie de 3 réplicas
([`despues/reparto-upstream-addr.txt`](despues/reparto-upstream-addr.txt)):

```bash
kubectl logs deploy/gateway -n polebet --since-time=2026-12-14T15:05:00Z \
  | grep -oE '10\.42\.[0-9]+\.[0-9]+:8081' | sort | uniq -c | sort -rn
```

| Réplica | Nodo | Peticiones | % |
|---|---|---|---|
| `gwrhs` (10.42.0.69) | jarvis | 12 510 | 40,8 % |
| `hcpsx` (10.42.0.75) | jarvis | 12 390 | 40,4 % |
| `n5gp9` (10.42.2.27) | cosqmint-desktop | 5 792 | 18,9 % |
| **Total** | | **30 692** | |

El total coincide con las 30 703 peticiones que registró k6 en los cuatro niveles. Las tres réplicas reciben
tráfico, y las dos de `jarvis` reciben casi lo mismo. La de `cosqmint-desktop` recibe menos de la mitad: está en
otro nodo, sus respuestas cruzan Tailscale y tardan más, así que mantiene conexiones abiertas más tiempo y
`least_conn` le manda menos. Round Robin le habría dado un tercio a cada una sin importar su latencia.

![Reparto por réplica](despues/capturas/reparto-upstream-addr.png)

![Peticiones por réplica](img/reparto-por-replica.png)

### Réplica caída a mitad de la prueba

k6 con 200 usuarios durante 40 s y, a los ~10 s, se borra una réplica en plena carga:

```bash
# terminal 1
kubectl get pods -n polebet -l app=orquestador -o wide -w
# terminal 2
BASE_URL=https://100.77.200.64 VUS=200 DURATION=40s k6 run --insecure-skip-tls-verify \
  --summary-export=despues/replica-caida/k6-200.json scripts/carga_d1.js
# terminal 3, a los ~10 s
kubectl delete pod -n polebet orquestador-bf847c8bd-gwrhs
```

| | 200 usuarios, 3 réplicas | 200 usuarios, borrando una réplica |
|---|---|---|
| Peticiones | 9 943 | 8 626 |
| **Fallidas** | 0 | **0 (0,00 %)** |
| Checks | 100 % | 100 % (8 622 de 8 622) |
| req/s | 309 | 199 |
| Mediana / p95 | 263 / 427 ms | 579 / 943 ms |

- **Ninguna petición falló.** El Gateway dejó de mandarle tráfico a la réplica borrada y siguió con las otras dos.
- **Kubernetes la reemplazó solo:** `gwrhs` (10.42.0.69, `jarvis`) desaparece y aparece `9bwzz` (10.42.1.8, en el
  nodo `fedora`), `Running 2/2` en menos de un minuto. Como el `upstream` usa `resolve`, el Gateway descubre la IP
  nueva sin reiniciarse.
- **El rendimiento bajó durante la prueba** (199 frente a 309 req/s, p95 943 frente a 427 ms): por unos segundos
  solo quedaron 2 réplicas, y el reemplazo arrancó en otro nodo, cuyas respuestas cruzan Tailscale. La corrida duró
  40 s y no 30 s, así que la comparación es aproximada.

![Pods antes y después del borrado](despues/replica-caida/pods-antes-y-despues.png)

![Resumen de k6 con la réplica caída](despues/replica-caida/k6-200.png)

### Comparación de algoritmos

Misma carga (200 usuarios, 30 s, 3 réplicas), cambiando solo el algoritmo del `upstream orquestador_pool` en
`nginx.conf`. Round Robin es el que usa Nginx cuando no se escribe ninguno, así que basta con comentar
`least_conn`; para `ip_hash` se escribe `ip_hash;`. En cada caso:

```bash
k8s/apps/gateway/configmap-nginx.sh
kubectl -n polebet rollout restart deploy/gateway
kubectl -n polebet rollout status deploy/gateway
BASE_URL=https://100.77.200.64 VUS=200 DURATION=30s k6 run --insecure-skip-tls-verify \
  --summary-export=despues/algoritmos/<algoritmo>.json scripts/carga_d1.js
kubectl logs deploy/gateway -n polebet | grep -oE '10\.42\.[0-9]+\.[0-9]+:8081' | sort | uniq -c | sort -rn
```

El reinicio del Gateway deja su log limpio, así que el conteo solo incluye esa prueba.

| Algoritmo | Reparto entre réplicas | req/s | Mediana | p95 | p95 billetera / eventos / apuesta | Fallos |
|---|---|---|---|---|---|---|
| **`least_conn`** | 40,8 / 40,4 / 18,9 % | **309** | **263 ms** | **427 ms** | 373 / 446 / 678 ms | 0 % |
| Round Robin | 2 490 / 2 490 / 2 490 (un tercio cada una) | 212 | 343 ms | 1 440 ms | 1 470 / 1 430 / 1 450 ms | 0 % |
| `ip_hash` | 6 906 / 0 / 0 (todo a una réplica) | 208 | 549 ms | 937 ms | 848 / 898 / 1 290 ms | 0 % |

![Comparación de algoritmos](img/comparacion-algoritmos.png)

- **Round Robin** reparte por turnos fijos sin mirar la carga: cada réplica recibió exactamente 2 490 peticiones.
  Las réplicas de otros nodos responden más lento por Tailscale, y como siguen recibiendo un tercio del tráfico,
  las peticiones se acumulan en ellas. El p95 se triplicó frente a `least_conn`.
- **`ip_hash`** manda todas las peticiones de una misma IP a la misma réplica. Como toda la carga de k6 sale de una
  sola IP, las 6 906 peticiones fueron a una sola réplica y las otras dos quedaron sin trabajo: con 3 réplicas
  rinde como con 1. En producción pasaría lo mismo con los jugadores detrás de una misma IP (una universidad, una
  oficina).
- **`least_conn`** manda cada petición a la réplica con menos conexiones abiertas, así que le manda menos a la
  réplica lenta. Fue el de más peticiones por segundo y menor latencia, y es el que queda configurado.

Esto, junto con el costo distinto de cada petición de PoleBet (una apuesta pasa por Motor y Pagos; una consulta
de eventos no), justifica `least_conn`.

**Límites de esta comparación.** Las tres corridas no tuvieron las réplicas en los mismos nodos, porque el cluster
cambió mientras se medía: con `least_conn` dos réplicas estaban en `jarvis` (el nodo del Gateway); con Round
Robin, una en `jarvis`, una en `cosqmint-desktop` y una en `fedora`; con `ip_hash` la réplica que recibió todo
estaba en `agente-vm-c3`, un nodo que entró al cluster durante la prueba, cuando `fedora` pasó a `NotReady`. Por
eso la diferencia de latencia no se debe solo al algoritmo. El reparto sí es propio de cada algoritmo y no depende
de los nodos.

Un primer intento de `ip_hash` dio dos IPs (4 208 y 1 849 peticiones): a mitad de la prueba `fedora` se cayó y su
réplica se recreó en `agente-vm-c3`, así que `ip_hash` recalculó y la IP de k6 pasó a otra réplica. En ningún
momento dos réplicas recibieron tráfico a la vez. Se repitió con el cluster estable.

![Round Robin](despues/algoritmos/round-robin.png)

![ip_hash](despues/algoritmos/ip-hash.png)

![ip_hash, primer intento con la caída de fedora](despues/algoritmos/ip-hash-primer-intento.png)

## Análisis

- **El balanceador reparte.** Las tres réplicas atienden peticiones (40,8 %, 40,4 % y 18,9 %) y la CPU del
  Orquestador se divide entre ellas (108, 151 y 121 m frente a 510 m de la réplica sola). La réplica del otro nodo
  recibe menos porque responde más lento por Tailscale, y `least_conn` se adapta a eso.
- **Mejora con carga media.** Con 100 usuarios el p95 bajó de 282 a 187 ms (−34 %), y bajaron las tres
  operaciones (billetera 222 → 147 ms, eventos 291 → 180 ms, apuesta 330 → 262 ms): cada réplica atiende menos
  peticiones a la vez.
- **El techo no subió.** Con 1 y con 3 réplicas el sistema llega a ~300 req/s y se satura entre 200 y 400
  usuarios. Con 400 usuarios, 3 réplicas dieron 277 req/s y p95 1308 ms, contra 299 req/s y 1187 ms con 1 réplica:
  una diferencia del orden de la variación entre corridas (el T4-14 midió 277 y 321 req/s en dos corridas del
  mismo nivel). Por eso **el Orquestador no es el cuello de botella**: agregar copias no movió el techo.
- **Dónde está el límite.** El T4-14 probó escalar Usuarios (el pod con más CPU) a 2 réplicas y tampoco mejoró. Lo
  más probable es Pagos con su Postgres en el nodo `jarvis`, que concentra el Gateway, las bases y los servicios de
  una réplica, o el propio generador de carga (un laptop por Tailscale). No se verificó.
- **Coincide con el T4-14.** Con 3 réplicas, Daniel midió 317 req/s con 200 usuarios y 277 req/s con 400; este D1
  dio 309 y 277. Dos laptops distintos chocan contra el mismo techo, así que el límite está en el cluster. La
  latencia de este D1 fue más baja (p95 1308 frente a 1840 ms con 400 usuarios), probablemente por la red de cada
  laptop.
- **`least_conn` es el mejor de los tres.** Con 200 usuarios dio 309 req/s y p95 427 ms; Round Robin, 212 req/s
  y 1 440 ms; `ip_hash`, 208 req/s y 937 ms, con todo el tráfico en una sola réplica.
- **Tolera la caída de una réplica.** Al borrar una réplica con 200 usuarios no falló ninguna petición, y
  Kubernetes creó el reemplazo en otro nodo en menos de un minuto. Con 1 réplica, esa misma caída habría dejado
  toda la API sin servicio hasta que arrancara el pod nuevo.
- **Errores.** Ningún 429 en ninguna corrida. Con 3 réplicas y 400 usuarios fallaron 7 de 9337 peticiones
  (0,07 %); con 1 réplica, ninguna.

## Limitaciones

- Una sola corrida de 30 s por nivel, en un cluster compartido con el equipo: diferencias menores al 10–15 % son
  ruido.
- Un solo usuario de prueba para todos los usuarios virtuales, y un solo generador de carga por Tailscale.
- Las réplicas quedan en nodos distintos (dos en `jarvis`, una en `cosqmint-desktop`), así que parte del tráfico
  cruza Tailscale. Por eso k6 corrió siempre desde el mismo laptop, y se guardó `kubectl get pods -o wide` antes de
  medir.
- `kubectl top` promedia la CPU en una ventana de unos segundos, así que es una lectura aproximada.
- La cabecera `X-Instancia` del Laboratorio 7 no se implementó (exige cambiar el Orquestador y publicar otra
  imagen). La réplica que atendió cada petición se ve con `$upstream_addr` en el log del Gateway.

## Qué cambia en las vistas

| Vista | Cambio |
|---|---|
| C&C (Guillermo) | El Gateway pasa a ser balanceador: conector `upstream` con `least_conn` hacia el pool de réplicas del Orquestador (`/api/`, `/api/ws`) y del Front (`/`). Antes era un conector uno a uno hacia una sola instancia |
| Despliegue (Tomás) | Orquestador con 3 réplicas y Front con 3 réplicas, repartidas entre nodos con `podAntiAffinity`. Nuevos Services headless `orquestador-headless` y `front-headless`, que resuelven a una IP por pod. El Gateway sigue con 1 réplica en el nodo servidor |
| Descomposición (Iván) | Configuración del Gateway: `nginx.conf` con los `upstream` `orquestador_pool` y `front_pool` y el `log_format con_instancia`; `rutas.conf` con `proxy_pass` hacia los pools. Sin cambios en el código de los servicios |
| Capas (Iván) | Sin cambios |
