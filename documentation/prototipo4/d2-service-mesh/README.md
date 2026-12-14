# D2 — Service Mesh con Linkerd (Desempeño)

Dueño: Daniel. Rama: `p4/service-mesh`, que se mergea de última, después de la tanda 2.
La instalación y los puertos están en [`k8s/linkerd/README.md`](../../../k8s/linkerd/README.md).

## Escenario

| Parte | Valor |
|---|---|
| Fuente | El Orquestador y el Motor, que llaman a Pagos con el `http.Client` de Go (conexiones keep-alive) |
| Estímulo | Carga sostenida de compras y consultas de billetera (k6 a través del Gateway) |
| Artefacto | Las llamadas internas Orquestador → Pagos, Motor → Pagos y Orquestador → Usuarios/Motor, con Pagos en 3 réplicas (C1) |
| Entorno | Operación normal en el cluster k3s del equipo, namespace `polebet`, con las NetworkPolicy del S3 aplicadas |
| Respuesta | El proxy de Linkerd reparte las llamadas por petición (EWMA) entre las réplicas, mide cada salto y lo cifra con mTLS, sin cambiar el código |
| Medida | El tráfico a Pagos se reparte **por petición y ponderado por latencia**: la réplica más lenta recibe menos que las rápidas. Se reporta, por réplica, el % de peticiones junto con su p50/p95 (`linkerd viz stat pod`), y el p95 del salto Orquestador → Pagos (`viz routes`). *(Reformulada después de la prueba; la versión original era 33 % ± 5 % por réplica, que EWMA no promete cuando las réplicas no rinden igual.)* |

## Problema

El D1 balancea la entrada (Gateway → Orquestador), pero las llamadas entre servicios no se balancean
bien ni se pueden medir:

- **Reparto por conexión.** El Service de Kubernetes reparte por conexión (capa 4). Como el `http.Client`
  de Go reutiliza conexiones, cada conexión manda todas sus peticiones a la misma réplica de Pagos y el
  reparto puede quedar desigual.
- **Sin métricas por salto.** Solo existe la latencia de punta a punta de k6.
- **Tráfico interno en claro.** El TLS del P3 termina en el Gateway; entre servicios el JSON y los tokens
  del escenario 4 viajan en HTTP plano.

## Táctica

**Schedule resources** (Manage Resources, Bass): el recurso compartido (las réplicas de Pagos) se asigna
por petición y según la latencia observada, no por conexión.

## Patrón

**Service Mesh**: un proxy (sidecar) en cada pod de aplicación, controlado por el plano de control de
Linkerd. La malla es infraestructura transversal, por debajo de la comunicación de cada servicio, y no
agrega módulos al código. Los reintentos se quedan en el código, junto al breaker del C4.

El Gateway queda sin sidecar, para que el reparto del D1 siga siendo atribuible a Nginx. Por eso la arista
Gateway → servicios no lleva mTLS. Las bases de datos y RabbitMQ también quedan fuera de la malla.

## Prototipo T4-08

Prueba en un k3s propio de un nodo (Linkerd edge-26.12.1), con 3 réplicas de un "Pagos falso"
(`traefik/whoami`) y un cliente keep-alive (`fortio -c 2`). Detalle, manifiestos y salidas en
[`prototipo-t4-08/`](prototipo-t4-08/README.md).

**Reparto antes y después** (3000 peticiones):

| | Réplica 1 | Réplica 2 | Réplica 3 | Latencia del cliente (prom. / p99) |
|---|---|---|---|---|
| Sin malla | 50,0 % | 50,0 % | 0,0 % | 0,68 ms / 1,14 ms |
| Con Linkerd | 32,3 % | 32,9 % | 34,7 % | 1,75 ms / 2,93 ms |

Sin malla, cada una de las 2 conexiones quedó pegada a una réplica y la tercera no recibió nada. Con la
malla, el reparto cumple la medida, a cambio de alrededor de 1 ms por petición (dos proxies en el camino).
`linkerd viz edges` muestra `SECURED √` en la arista cliente → Pagos, y el `tcpdump` pasa de mostrar la
cabecera `Authorization` en claro a mostrar solo TLS.

**Fallo con las NetworkPolicy y arreglo.** Con las políticas del estilo del S3 (default deny, DNS y egress
solo dentro del namespace), los pods mallados no arrancan: el proxy no llega al plano de control y se queda
en `Init:1/2`. Con el egress al plano de control arrancan, pero las llamadas dan timeout, porque entre pods
mallados el proxy cliente le habla al 4143 del servidor. El arreglo es un archivo nuevo de políticas
(`k8s/red/linkerd.yaml`), que se suma a las de Tomás:

- Egress de los pods mallados al namespace `linkerd`: TCP 8080, 8086 y 8090.
- Ingress al 4143 de los servidores mallados, desde los mismos orígenes que su puerto de app.
- Ingress desde `linkerd-viz` al 4191 (métricas).
- 4190 (tap) no se abre. Los probes del kubelet no necesitan regla.

## Evidencia con PoleBet

Scripts en [`antes/`](antes/evidencia.sh) y [`despues/`](despues/evidencia.sh), con la carga de
[`k6-compra-billetera.js`](k6-compra-billetera.js) (`POST /api/billetera/compras` y `GET /api/billetera`).
Los scripts no aplican manifiestos; `kubectl apply/label` los corre Daniel. Cada paso queda en
`salidas/NN-nombre.txt`.

**Orden**

0. **Preparar la prueba.** Registrar un jugador de prueba (`POST /api/registro` por el Gateway, por ejemplo
   `d2-antes@prueba.co`) y pasar `EMAIL`/`PASSWORD` a los scripts; el login de k6 falla (401) si el usuario no existe.
   Subir la zona `api_req` del S5 en el ConfigMap `gateway-nginx` (de 50 a 5000 r/s), reiniciar el Gateway y devolverla al terminar.
   Necesitan `k6` y, para el "después", el CLI `linkerd` edge-26.12.1.
1. **Antes** (Deployments sin inyectar, Pagos en 3 réplicas, NetworkPolicy del S3):
   `BASE_URL=https://<IP> bash documentation/prototipo4/d2-service-mesh/antes/evidencia.sh`
2. Instalar Linkerd según [`k8s/linkerd/README.md`](../../../k8s/linkerd/README.md), aplicar las anotaciones
   y reiniciar: `kubectl -n polebet rollout restart deploy orquestador usuarios motor pagos admin`.
3. **Después**: `BASE_URL=https://<IP> bash documentation/prototipo4/d2-service-mesh/despues/evidencia.sh`

`VUS` (30) y `DURATION` (60s) se cambian por variable de entorno y deben ser iguales en las dos corridas.

**Rate limit del S5.** Durante la prueba hay que subir el límite del Gateway (zona `api_req`), como dice el
roadmap, para medir Pagos y no el limitador. El script acepta 429 como respuesta válida, pero un 429
frecuente falsea el reparto y las latencias.

**Qué se espera ver**

- Antes: reparto desigual entre las 3 réplicas (conexiones keep-alive pegadas), solo la latencia de k6 y el
  `tcpdump` Orquestador → Pagos con JSON y token en claro.
- Después: reparto más parejo entre réplicas (se reporta tal cual), p95 del salto Orquestador → Pagos en `viz routes`, `SECURED` en
  `viz edges` y `tcpdump` con TLS ilegible. Gateway → servicios sigue sin mTLS.

Si el reparto ya era parejo en el antes, o si la malla agrega latencia, se reporta tal cual. El escenario
se sostiene entonces en las métricas por salto, que antes no existían, y en el mTLS.

## Resultados en el cluster del equipo (13 dic)

Cluster k3s de 4 nodos, Orquestador y Pagos en 3 réplicas, 30 VUs durante 60 s con
[`k6-compra-billetera.js`](k6-compra-billetera.js) (usuario `d2-antes@prueba.co`). Salidas en
[`antes/salidas/`](antes/salidas/) y [`despues/salidas/`](despues/salidas/).

**Se subió la zona `api_req` del S5 de 50 a 5000 r/s durante la prueba y se devolvió a 50 r/s al terminar.** Una primera
corrida con el límite en 50 r/s dio ~97 % de respuestas 429 en el Gateway y no mide a Pagos: queda guardada en
`antes/salidas-con-429/` y `despues/salidas-con-429/`, solo como referencia.

| | Antes (sin sidecar) | Después (Linkerd) |
|---|---|---|
| Peticiones en 60 s | 6250 (102/s) | 8988 (148/s) |
| p95 global / compra / billetera | 958 / 1104 / 637 ms | 454 / 523 / 236 ms |
| Pagos, réplica 1 / 2 / 3 | 31,7 / 28,1 / 40,7 % | 16,2 / 40,0 / 43,8 % |
| JSON y `X-Internal-Service-Token` en el `tcpdump` | en claro | no se ve |
| `viz edges` | no aplica | `SECURED √` en orquestador → pagos y motor → pagos |

- **El reparto por réplica no mejora y no llega a 33 % ± 5 %** (ni antes ni después). Con 3 réplicas del Orquestador, cada una
  con su propia conexión keep-alive a Pagos, el reparto por conexión ya sale razonable sin malla. Con la malla, EWMA manda
  menos tráfico a la réplica de Pagos que responde más lento (la de `kali`, p50 224 ms): reparto por latencia, no parejo.
- **Con la medida reformulada, el resultado es coherente con la táctica.** La réplica de `kali` tuvo p50 224 ms / p95 774 ms y
  recibió 16,2 % de las peticiones (1473); las otras dos, con p50 de 81 y 82 ms, recibieron 40,0 % y 43,8 %
  (`despues/salidas/02-reparto-por-replica.txt`). Es lo que hace EWMA: más tráfico a quien responde más rápido. Con la
  medida original, 33 % ± 5 %, **no cumple** (ver arriba).
- **La mejora de p95 y de peticiones por segundo no se puede atribuir solo a la malla.** Es un cluster compartido, con pods
  en nodos distintos y otros usuarios; las dos corridas no son del mismo estado de los pods.
- **Lo que sí aporta la malla:** mTLS en las aristas internas, métricas por salto y por ruta
  (`POST /internal/purchases` p95 463 ms, `GET /internal/wallets/{id}` p95 184 ms) que antes no existían, y el token del
  escenario 4 ya no viaja legible entre servicios. El token se mantiene como autorización.
- `evidencia.sh` (antes y después) ya hace el `tcpdump` contra un pod con contenedor efímero, porque `kubectl debug` no acepta
  `deploy/<nombre>`; el token queda recortado a 8 caracteres en la salida. El resumen de k6 ya trae p95 por ruta.

Capturas: Viz ([Deployments](img/viz-01-deployments.png), [Pagos](img/viz-02-pagos.png),
[Orquestador](img/viz-03-orquestador.png)) y terminal ([reparto](img/cli-01-reparto-pagos.png),
[aristas](img/cli-02-edges-secured.png), [rutas](img/cli-03-routes-orquestador-pagos.png)). Las de terminal están
dibujadas a partir de la salida real de cada comando, no son capturas de pantalla. Las pruebas finales con todo integrado
están en [`../t4-14-performance/`](../t4-14-performance/README.md).

![Viz: Pagos](img/viz-02-pagos.png)

## Los tokens del escenario 4 se quedan (T4-13.4)

La malla no reemplaza los tokens de servicio del escenario 4 del P3. mTLS autentica **pods** (identidad de la cuenta de servicio) y
cifra el salto; el token `X-Internal-Service-Token` autoriza **qué servicio puede llamar qué endpoint** (por ejemplo, solo el
Orquestador y el Motor llaman a `/internal/*` de Pagos). Son dos capas distintas, así que se mantienen las dos. Evidencia en el cluster:
sin malla, el `tcpdump` Orquestador → Pagos mostraba el JSON y el token legibles (`antes/salidas/05-tcpdump.txt`); con malla ya no se ve
nada en claro (`despues/salidas/06-tcpdump.txt`), pero Pagos sigue exigiendo el token (sin él responde 401, comprobado desde el pod del Orquestador). Pendiente de confirmar con William (T4-13.4).

## Qué cambia en las vistas

- **C&C (Guillermo):** un sidecar (`linkerd-proxy`) en cada conector entre servicios de aplicación, que aporta
  reparto por petición (EWMA), métricas y mTLS, más el plano de control de Linkerd. La arista
  Gateway → servicios queda sin mTLS.
- **Despliegue (Tomás):** namespaces `linkerd` y `linkerd-viz`; contenedor `linkerd-proxy` en orquestador,
  usuarios, motor, pagos y admin. Sin sidecar: gateway, front, ingestor, pagos-consumer, bases y RabbitMQ.
- **Capas (Iván):** la malla es infraestructura transversal, por debajo de la comunicación de cada servicio.
- **Descomposición (Iván):** sin módulos nuevos; los reintentos siguen en el código.
