# C4 — Evidencia en el cluster del equipo

El después del C4 corrido con `scripts/correr_c4_k8s.sh` en el cluster k3s del equipo. Se tomó el 2026-12-14
(horas en UTC en las tablas, como en los logs). El antes no se repitió acá: las imágenes `p4` ya traen el
breaker, y publicar unas sin breaker exige la cuenta `polebet2e`. El antes está en
[Compose](../antes/README.md) y en el [k3s de un nodo](../k8s-local/README.md), con números casi iguales entre
sí.

## Qué se desplegó

- **Cluster:** k3s v1.37.3 con 4 nodos unidos por Tailscale: `jarvis` (servidor) y `fedora`, `kali` y
  `cosqmint-desktop` (agentes). El Gateway se publica en el 443 del servidor.
- **Dónde quedó cada pod** (`despues/salidas/estado-inicial.txt`): Gateway y Motor en `jarvis`, Orquestador en
  `fedora` y una réplica de Pagos en cada agente. El Orquestador tenía 1 réplica, así que los contadores ven
  todas sus conexiones.
- **Imágenes:** las publicadas en Docker Hub (`polebet2e/polebet-*:p4`). `estado-inicial.txt` trae el digest
  del Orquestador y del Motor.
- **Carga:** k6 en Docker en uno de los agentes, entrando al Gateway por Tailscale
  (`BASE_URL=https://100.77.200.64`).

## Comandos

```bash
export KUBECONFIG=~/.kube/config                # kubeconfig del servidor, con su IP de Tailscale
BASE_URL=https://100.77.200.64 scripts/correr_c4_k8s.sh despues
docker run --rm -v "$PWD:/repo" -w /repo python:3.12-slim \
  sh -c "pip install -q matplotlib && python scripts/graficar_c4.py documentation/prototipo4/c4-circuit-breaker/k8s"
```

## Resultado

| Medida | Cluster del equipo | k3s de un nodo |
|---|---|---|
| p95 `GET /api/billetera` | 224 ms | 29 ms |
| p95 `POST /api/billetera/compras` | 553 ms | 183 ms |
| Con el circuito abierto, billetera / compra: mediana | **34 ms / 36 ms** | — |
| Con el circuito abierto, billetera / compra: p95 | 186 ms / 202 ms | 65 ms / 69 ms |
| Ídem sin el tramo de red lenta (segundos 50–64) | **55 ms / 47 ms** | — |
| `GET /api/posiciones` (no depende de Pagos) | 0 % de fallos, p95 129 ms | 0 % de fallos, p95 23 ms |
| Peticiones en vuelo Gateway → Orquestador (máx.) | 27 antes de abrirse; 33 al volver Pagos | 30 |
| Conexiones Orquestador → Pagos (máx.) | 30 | 30 |
| Usuarios virtuales de k6 (máx.) | 63 | 36 |
| Iteraciones descartadas por k6 | 2 | 8 |
| Fallos (billetera / compra) | 54,4 % / 55,6 % | 55,1 % / 55,2 % |
| Cortes del WebSocket | 0 | 0 |

**El breaker se comporta igual que en el k3s de un nodo:** se abre a los 7 s de la falla, la prueba semiabierta
falla mientras Pagos sigue colgado, y se cierra solo cuando Pagos vuelve. Con el circuito abierto, el 503 sale
sin esperar a Pagos y el Gateway casi no tiene peticiones esperando (0 a 3).

**El p95 con el circuito abierto queda por encima de los 100 ms del roadmap, por la red y no por el breaker:**

- **Medición:** las peticiones que terminaron entre el segundo 31 y la vuelta de Pagos (segundo 80). Empieza 3 s
  después de la apertura, cuando ya terminaron las que estaban esperando a Pagos desde antes (su timeout es de
  3 s).
- **Tramo lento:** entre los segundos 50 y 64 también se puso lenta `GET /api/posiciones`, que no pasa por Pagos
  (su mediana por segundo, normalmente de 45 ms, llegó a entre 130 y 250 ms en varios de esos segundos). En ellos el Gateway tenía 0 o 1 peticiones esperando
  al Orquestador, así que la demora estuvo entre k6 y el Gateway: en Tailscale, entre el agente que generaba la
  carga y el servidor.
- **Sin ese tramo:** el p95 con el circuito abierto es de 55 ms (billetera) y 47 ms (compra), y el de posiciones
  baja de 181 ms a 70 ms.
- **Base:** el número que cumple el criterio en una red sin ruido es el del [k3s de un nodo](../k8s-local/README.md)
  (65 / 69 ms) y el de [Compose](../despues/README.md) (20 / 26 ms).

**Al volver Pagos hay un pico corto.** Entre los segundos 102 y 110, ya con el circuito cerrado, algunas
peticiones de billetera y compra tardaron hasta 1,5 s, sin ningún error. Es la latencia de las 3 réplicas nuevas
de Pagos recién arrancadas en nodos distintos: posiciones no se movió, y los logs del Orquestador no tienen
nada en esa ventana. Es el pico de la gráfica de conexiones en el segundo ~104.

Línea de tiempo (`despues/salidas/linea-de-tiempo.txt` y los logs):

| Hora (UTC) | Segundo | Qué pasa |
|---|---|---|
| 02:38:39 | 0 | Arranca la carga |
| 02:38:59 | 20 | El pod colgado recibe `app=pagos` y `pagos` baja a 0 |
| 02:39:06 | 27 | Orquestador: `cerrado -> abierto` |
| 02:39:32 | 53 | Motor: `cerrado -> abierto` (sus workers consultan cada 5 s) |
| 02:39:36 | 57 | Orquestador: `abierto -> semiabierto`; la llamada de prueba espera 3 s… |
| 02:39:39 | 60 | …y falla: `semiabierto -> abierto` |
| 02:39:59 | 80 | `pagos` vuelve a 3 réplicas |
| 02:40:07 | 88 | Motor: `abierto -> semiabierto -> cerrado` |
| 02:40:09 | 90 | Orquestador: `abierto -> semiabierto -> cerrado`, **10 s** después de pedir que Pagos vuelva |
| 02:40:11 | 92 | Las 3 réplicas de Pagos listas; se borra el pod colgado |
| 02:40:41 | 122 | Termina la carga |

El Orquestador cierra el circuito antes de que estén las 3 réplicas: le basta con que la primera esté lista
cuando hace la llamada de prueba.

![p95 de la billetera por segundo](c4-latencia.png)

![Peticiones en vuelo](c4-en-vuelo.png)

Los contadores de conexiones de esta corrida siguen unos 150 s después del fin de la carga (un `kubectl exec`
quedaba vivo al terminar; ya está corregido en el script). Son mediciones reales con el sistema en reposo, y
las gráficas cortan en el fin de la carga.
