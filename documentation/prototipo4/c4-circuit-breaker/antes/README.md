# C4 — Evidencia antes (sin circuit breaker)

Tomada en Docker Compose el 2026-12-10, con las imágenes del Orquestador y del Motor construidas antes de
`p4/circuit-breaker` (sin breaker: el log muestra los 3 intentos y ninguna línea `circuito`). El roadmap permite tomarla en Compose mientras se desarrolla; la versión en Kubernetes
queda pendiente de que Pagos esté en el cluster (ver el README del escenario).

## Comandos

Desde la raíz del repo, con el sistema arriba (`docker compose up -d`):

```bash
scripts/correr_c4.sh antes
```

El script hace esto (detalle en su encabezado):

1. Arranca k6 (`grafana/k6:1.4.2`, `scripts/c4_circuit_breaker.js`): 120 s de carga constante, con un
   jugador propio de la prueba (`c4.jugador@polebet.co`, se registra si no existe):

   | Ruta | Peticiones/s | Depende de Pagos |
   |---|---|---|
   | `GET /api/billetera` | 10 | Sí |
   | `POST /api/billetera/compras` (1000 COP, `Idempotency-Key` nueva cada vez) | 2 | Sí |
   | `GET /api/posiciones` | 5 | No (Orquestador → Motor) |
   | `/api/ws` abierto toda la prueba | 1 conexión | No (Motor) |

   Son ~17 peticiones/s, por debajo del límite de 50/s por IP del Gateway (escenario 5 del P3), así que no
   hace falta subirlo.
2. En el segundo 20: `docker pause arqui_pagos`. Pagos queda **colgado**: el kernel sigue aceptando
   conexiones en el puerto 8000, pero el proceso no responde. Es el peor caso: cada llamada espera su timeout
   completo. Con `docker stop` el nombre `pagos` deja de resolver y las llamadas fallan en milisegundos.
3. En el segundo 80: `docker unpause arqui_pagos`.
4. Cada segundo cuenta las conexiones abiertas Gateway → Orquestador (`:8081`) y Orquestador → Pagos (`:8000`),
   con un `busybox` en la red de cada contenedor (`netstat -tn`).
5. Guarda los logs del Orquestador y del Motor.

## Salidas (`salidas/`)

| Archivo | Contenido |
|---|---|
| `k6-salida.txt` | Resumen de k6 por ruta |
| `k6-resumen.json` | El mismo resumen en JSON (`--summary-export`) |
| `k6-peticiones.csv.gz` | Cada petición con su duración y estado (`--out csv`), base de las gráficas |
| `linea-de-tiempo.txt` | Segundos epoch de inicio, pausa, vuelta y fin |
| `conexiones-gateway-orquestador.txt`, `conexiones-orquestador-pagos.txt` | `segundo conexiones`, una línea por segundo |
| `log-orquestador.txt`, `log-motor.txt` | Logs durante la prueba |

## Resultado

Fragmento de `k6-salida.txt`:

```
http_req_duration
  { ruta:billetera }...........: avg=4.56s    med=1.73s   p(90)=9.61s   p(95)=9.61s   max=9.62s
  { ruta:compra }..............: avg=4.89s    med=5.57s   p(90)=9.61s   p(95)=9.62s   max=9.62s
  { ruta:posiciones }..........: avg=12.37ms  med=11.61ms p(90)=16.85ms p(95)=17.84ms max=41.35ms
http_req_failed
  { ruta:billetera }...........: 42.97% 483 out of 1124
  { ruta:compra }..............: 46.66% 112 out of 240
  { ruta:posiciones }..........: 0.00%  0 out of 601
dropped_iterations.............: 77
vus............................: max=115
ws_cortes......................: 0
```

- **p95 de 9,6 s** en las dos rutas de Pagos: `3 intentos × 3 s + 200 ms + 400 ms`. Así se ve en el log:

  ```
  servicio no disponible: GET /internal/wallets/… tras 3 intento(s): … context deadline exceeded (Client.Timeout exceeded …)
  ```
- **Hasta 115 peticiones colgadas a la vez** (gráfica `../c4-en-vuelo.png`), y 109 conexiones del
  Orquestador hacia un Pagos que no responde. La cifra sube durante toda la pausa: nada corta la espera. k6
  llegó a descartar 77 iteraciones por falta de usuarios virtuales libres.
- Entre los segundos 20 y 30 **no termina ninguna** petición de la billetera: todas están esperando (hueco en
  `../c4-latencia.png`).
- Los siete clientes del Motor hacia Pagos también esperan su timeout en cada vuelta (`log-motor.txt`:
  `HU2-10: listar mercados por liquidar: … Client.Timeout exceeded`).
- Lo que no depende de Pagos **no se degradó** con esta carga: posiciones mantuvo su p95 (17,8 ms) y el
  WebSocket no se cortó. El costo de Pagos colgado lo pagan los recursos ocupados (conexiones del Gateway y
  goroutines del Orquestador) y la espera de los jugadores. Con más carga esas conexiones se acercan al límite
  del Gateway (`worker_connections 1024` por worker), pero el rate limiting por IP del P3 no deja llegar ahí
  desde una sola máquina de prueba.
