# C4 — Evidencia después (con circuit breaker)

Tomada en Docker Compose el 2026-12-10 con la rama `p4/circuit-breaker`, con la misma prueba y la misma carga
del [antes](../antes/README.md).

## Comandos

Desde la raíz del repo:

```bash
# Orquestador y Motor con el breaker
docker compose build orquestador motor
docker compose up -d orquestador motor

# La misma prueba: Pagos colgado del segundo 20 al 80
scripts/correr_c4.sh despues

# Gráficas antes/después (../c4-latencia.png y ../c4-en-vuelo.png)
docker run --rm -v "$PWD:/repo" -w /repo python:3.12-slim \
  sh -c "pip install -q matplotlib && python scripts/graficar_c4.py"
```

Las pruebas unitarias del breaker (criterio de T4-06), sin instalar Go:

```bash
docker run --rm -v "$PWD/services/orquestador:/src" -w /src golang:1.25 go test -race ./internal/circuito ./internal/interno
docker run --rm -v "$PWD/services/motor:/src" -w /src golang:1.25 go test -race ./internal/circuito ./internal/apostar ./internal/torneos
```

## Resultado

Fragmento de `salidas/k6-salida.txt`:

```
http_req_duration
  { ruta:billetera }...........: avg=88.6ms   med=12.61ms p(90)=21.01ms p(95)=27ms    max=6.6s
  { ruta:compra }..............: avg=123.86ms med=20.18ms p(90)=59.08ms p(95)=63.99ms max=3.21s
  { ruta:posiciones }..........: avg=12.8ms   med=11.89ms p(90)=17.95ms p(95)=19.77ms max=24.93ms
http_req_failed
  { ruta:billetera }...........: 55.10% 658 out of 1194
  { ruta:compra }..............: 55.18% 133 out of 241
  { ruta:posiciones }..........: 0.00%  0 out of 601
dropped_iterations.............: 7
vus............................: max=33
ws_cortes......................: 0
```

Línea de tiempo (`salidas/linea-de-tiempo.txt` y los logs, hora UTC):

| Hora | Segundo | Qué pasa |
|---|---|---|
| 12:56:09 | 0 | Arranca la carga |
| 12:56:29 | 20 | `docker pause arqui_pagos` |
| 12:56:32 | 23 | Orquestador: `circuito hacia pagos:8000: cerrado -> abierto` (5 fallos seguidos) |
| 12:56:57 | 48 | Motor: `circuito hacia pagos: cerrado -> abierto` (sus workers consultan cada 5 s) |
| 12:57:02 | 53 | Orquestador: `abierto -> semiabierto`; la llamada de prueba espera 3 s… |
| 12:57:05 | 56 | …y falla: `semiabierto -> abierto` (Pagos sigue colgado) |
| 12:57:29 | 80 | `docker unpause arqui_pagos` |
| 12:57:32 | 83 | Motor: `abierto -> semiabierto`, `semiabierto -> cerrado` |
| 12:57:35 | 86 | Orquestador: `abierto -> semiabierto`, `semiabierto -> cerrado` |
| 12:58:11 | 122 | Termina la carga |

Con el circuito abierto, el log del Orquestador muestra el corte sin tocar la red y sin reintentos:

```
servicio no disponible: GET /internal/wallets/…: Get "http://pagos:8000/internal/wallets/…": circuito abierto hacia pagos:8000
```

## Contra lo que pedía el roadmap

| Criterio | Resultado |
|---|---|
| Después de N fallos, el 503 llega en menos de 100 ms | Sí: p95 27 ms en billetera y 64 ms en compra (antes 9,6 s) |
| El log muestra cerrado → abierto → semiabierto → cerrado | Sí, en los dos servicios (tabla de arriba) |
| Al volver Pagos, se recupera solo en el tiempo configurado (30 s) | Sí: 6 s después de volver, sin reiniciar nada |
| El WebSocket de posiciones nunca se corta | Sí: `ws_cortes = 0` |
| Las demás rutas no se degradan | Posiciones: p95 19,8 ms y 0 % de fallos (como en el antes) |

Peticiones en vuelo Gateway → Orquestador: máximo **30** contra 115 en el antes, y solo durante los ~3 s que
tarda en abrirse el circuito. Después quedan en 0 hasta el final de la pausa.

La tasa de fallos sube (43 % → 55 %) porque el circuito responde 503 a todo lo que llega con Pagos caído, en
vez de dejar las peticiones esperando hasta que algunas alcancen a terminar cuando Pagos vuelve. La
explicación está en la sección 5 del [README del escenario](../README.md).
