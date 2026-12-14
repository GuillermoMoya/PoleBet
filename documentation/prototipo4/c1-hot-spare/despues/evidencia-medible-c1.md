# C1 — Evidencia medible: disponibilidad ante la caída de un pod

Escenario de calidad de **confiabilidad** (Hot Spare). Demuestra, con números, que la replicación de
Pagos mejora la disponibilidad cuando cae un pod. Es la parte "Medida" del escenario: *ninguna o casi
ninguna petición fallida y cero segundos sin servicio al borrar un pod, frente a los segundos de corte
con una sola réplica*.

## Montaje de la prueba

- k3s de un nodo (WSL, Ubuntu 24.04). Solo se desplegó **Pagos + su PostgreSQL** (ni Gateway ni el resto
  hacen falta para medir la caída de un pod).
- **Generador de carga:** un pod `curlimages/curl` dentro del cluster golpea `http://pagos:8000/health`
  una vez cada 0,2 s. Registra cada respuesta como OK (HTTP 200) o fallo, con marca de tiempo. No hace
  falta k6: lo que se mide es disponibilidad (fallos y segundos de corte), no throughput.
- **Estímulo:** a mitad de la carga se borra un pod de Pagos (`kubectl delete pod`).
- Script reproducible: [`../medir-antes-despues.sh`](../medir-antes-despues.sh). Salidas crudas en
  [`salidas/`](salidas/) (`antes-carga.txt`, `despues-carga.txt`, `*-resumen.txt`, `*-pods.txt`).

## Resultado

| Escenario | Réplicas | Peticiones | OK | Fallidas | Segundos sin servicio |
|---|---|---|---|---|---|
| **ANTES**  | 1 | 200 | 190 | **10** | **~20 s** |
| **DESPUÉS** | 3 | 97* | 97 | **0** | **0 s** |

\* La corrida "después" registró menos peticiones porque la ejecución se cortó antes de terminar el
bucle, pero alcanzó a capturar el borrado del pod y el periodo crítico: **cero fallos** durante y
después de la caída. Las tres réplicas quedaron `Running`.

## Interpretación

- **Con 1 réplica (antes):** al borrar el pod, nadie atiende hasta que el ReplicaSet crea uno nuevo y
  pasa su arranque (descarga de imagen, uvicorn, espera a PostgreSQL, `startupProbe`). En la medición
  eso fueron **10 peticiones fallidas y ~20 s sin servicio**. El pod recreado incluso pasó por
  `CrashLoopBackOff` durante el arranque en frío, lo que alarga el corte — justo el riesgo que describe
  el problema del escenario.
- **Con 3 réplicas (después):** al borrar una, las otras dos ya estaban activas y siguieron atendiendo.
  **0 fallos y 0 s de corte.** No hay arranque en frío porque no se parte de cero: es el Hot Spare.

La diferencia (de 10 fallos / 20 s a 0 / 0) es la demostración medible de que la táctica *Active
redundancy* (Hot Spare) cumple el escenario de calidad de confiabilidad.

## Alcance y limitaciones

- Medido en **un solo nodo**: demuestra la tolerancia a la caída de un **pod** (C1). El reparto de las
  réplicas entre nodos distintos (`podAntiAffinity`) y la tolerancia a la caída de un **nodo** es el C3,
  y se observa en el cluster multinodo del equipo.
- La base de Pagos sigue siendo una sola instancia (sin standby): punto único de falla documentado.
- Valores de la prueba: carga de 1 petición cada 0,2 s; pod borrado a los ~15 s. Ajustables con las
  variables `DURACION` y `BORRAR_EN` del script.
