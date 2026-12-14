# Escenario C1 — Confiabilidad: Replication / Hot Spare de Pagos

**Prototipo 4 · Atributo de calidad: confiabilidad (disponibilidad) · Dueño: Guillermo Moya Romero**

Patrón **Replication (Hot Spare)**, táctica **Active redundancy** (Bass, Clements y Kazman — tácticas de
disponibilidad; el Laboratorio 8 lo presenta como *hot spare*). Este informe sigue la misma estructura que
los escenarios del Prototipo 3 (`p3_2e`): escenario de calidad en seis partes, problema sobre las vistas,
evidencia *antes*, táctica y patrón, evidencia *después* y qué cambia en las vistas.

## 1. Escenario de calidad

| Parte | Descripción |
|---|---|
| **Fuente** | Un pod del servicio Pagos (o el proceso que corre dentro de él) |
| **Estímulo** | El pod falla o se elimina mientras los jugadores compran tokens, apuestan y cobran |
| **Artefacto** | El servicio Pagos (API HTTP) y su Deployment en Kubernetes |
| **Entorno** | Operación normal, bajo carga |
| **Respuesta** | Las demás réplicas, que ya estaban activas, siguen atendiendo sin arranque en frío; el ReplicaSet crea un reemplazo |
| **Medida de la respuesta** | Ninguna o casi ninguna petición fallida y cero segundos sin servicio al caer un pod, frente a la ventana de corte que ocurre con una sola instancia |

## 2. Problema de la arquitectura actual

En la vista C&C y en la de despliegue del Prototipo 3, **Pagos es una sola instancia**. Es el dueño de
PostgreSQL Pagos y lo invocan el Orquestador (billetera, compra, inscripción) y el Motor (débitos y
liquidación). Si ese único proceso cae, **nadie puede comprar tokens, apostar ni cobrar** hasta que
Kubernetes levante otro pod. Y ese reemplazo implica un **arranque en frío**: descargar la imagen, iniciar
uvicorn, esperar a que PostgreSQL responda y pasar las *probes*. Durante todo ese hueco, cada petición a
Pagos falla. Pagos es, por tanto, un punto único de falla en la ruta crítica del juego.

## 3. Evidencia "antes" (Pagos con 1 réplica)

Se desplegó Pagos con `replicas: 1` y su PostgreSQL en un k3s de un nodo. Un generador de carga dentro del
cluster (un pod que consulta `http://pagos:8000/health` una vez cada 0,2 s) registró cada respuesta como OK
o fallo con marca de tiempo. A mitad de la prueba se eliminó el pod de Pagos (`kubectl delete pod`).

**Resultado:** mientras Kubernetes recreaba el pod, el servicio quedó sin atender durante varios segundos y
una parte de las peticiones falló. El detalle por corrida y los promedios están en la sección 6; en promedio
fueron **7,3 peticiones perdidas y 3,7 s sin servicio** por corrida.

## 4. Táctica y patrón

**Active redundancy (Hot Spare)**, con la definición del Laboratorio 8:

- `replicas: 3` en el Deployment de Pagos: tres instancias **activas**, todas atendiendo. No hay primaria ni
  standby; cuando una cae, las otras ya estaban sirviendo tráfico (no hay arranque en frío).
- `podAntiAffinity` *preferred* con `topologyKey: kubernetes.io/hostname`: reparte las réplicas entre nodos
  distintos, para que la caída de un nodo (escenario C3) no se lleve todas a la vez. *Preferred* no bloquea
  el arranque cuando solo hay un nodo.
- El consumidor AMQP de Pagos se queda con **una** réplica: procesa la cola del administrador (prefetch 1) y
  no está en la ruta del juego.
- La base de Pagos sigue siendo **una sola instancia** (sin standby de PostgreSQL): punto único de falla
  documentado como limitación conocida.

**Implementación.** `k8s/apps/pagos/deployment.yaml` pasa de `replicas: 1` a `replicas: 3` y añade el
`podAntiAffinity`. Para que las tres réplicas no choquen al crear las tablas la primera vez, `init_db`
(`services/pagos/app/db.py`) toma un `pg_advisory_xact_lock` antes de `create_all`. Una `startupProbe` evita
que un arranque lento (espera de PostgreSQL) reinicie los pods.

## 5. Evidencia "después" (Pagos con 3 réplicas)

La misma prueba, ahora con tres réplicas activas repartiendo el tráfico. En cada corrida se eliminó un pod a
mitad de la carga; las otras dos siguieron atendiendo y el ReplicaSet creó el reemplazo. Las tres réplicas se
mantuvieron `Running` y el Service conservó endpoints listos durante todo el borrado. En las tres corridas el
resultado fue **0 fallos y 0 segundos de corte**.

## 6. Comparación antes / después (3 corridas)

El experimento se repitió **tres veces** para capturar la variabilidad. En cada corrida la carga fue de 1
petición cada 0,2 s durante 30 s (150 peticiones), con el pod eliminado hacia el segundo 12. Todos los datos
son mediciones reales (ninguno simulado).

| Corrida | Réplicas | Peticiones | Correctas | Fallidas | Segundos sin servicio |
|---|---|---|---|---|---|
| 1 | 1 (antes)  | 150 | 143 | 7 | 3,0 |
| 1 | 3 (después) | 150 | 150 | **0** | **0** |
| 2 | 1 (antes)  | 150 | 139 | 11 | 6,0 |
| 2 | 3 (después) | 150 | 150 | **0** | **0** |
| 3 | 1 (antes)  | 150 | 146 | 4 | 2,0 |
| 3 | 3 (después) | 150 | 150 | **0** | **0** |
| **Promedio** | **1 (antes)**  | 150 | 143 | **7,3** | **3,7** |
| **Promedio** | **3 (después)** | 150 | 150 | **0,0** | **0,0** |

![Comparación de fallos y tiempo sin servicio, antes vs después, en las 3 corridas](despues/salidas/multi/grafica-c1.png)

**Lectura.** Con una sola réplica, la caída del pod produjo fallos y corte en **las tres** corridas (entre 4
y 11 peticiones perdidas, 2 a 6 s sin servicio; promedio 7,3 fallos y 3,7 s). Con tres réplicas, **las tres**
corridas dieron **0 fallos y 0 s de corte**. La consistencia entre corridas confirma que no es casualidad: la
táctica *Active redundancy* (Hot Spare) cumple, de forma medible y repetible, el escenario de calidad —
elimina el arranque en frío ante la caída de un pod y mantiene la disponibilidad del servicio.

> Nota: una corrida inicial exploratoria (carga de 200 peticiones) midió 10 fallos y ~20 s de corte en el
> "antes", porque el pod recreado pasó además por `CrashLoopBackOff`. Es un caso peor real y coherente con la
> tendencia; las tres corridas de la tabla usan todas los mismos parámetros para que sean comparables entre sí.

## 7. Qué cambia en las vistas

- **C&C:** el componente **Pagos (API)** pasa a dibujarse como **3 réplicas activas** (Hot Spare); los
  conectores Orquestador → Pagos y Motor → Pagos llegan a cualquiera de las tres (balanceo interno del
  Service). El **Pagos-consumer** sigue con 1 réplica (solo AMQP). **PostgreSQL Pagos** sigue siendo una
  **instancia única**: punto único de falla.
- **Despliegue:** 3 pods de Pagos repartidos en nodos distintos (`podAntiAffinity`); PG Pagos (un pod)
  fijado al nodo servidor.
- **Capas y descomposición:** sin cambios (la replicación no agrega módulos).

## 8. Diferencia con el escenario C3 (Cluster)

Aquí falla **un pod** de un solo servicio (Pagos), sin tocar ningún nodo. En el C3 falla **un nodo** completo
y Kubernetes reprograma todos sus pods. El Hot Spare del C1 se demuestra sin tumbar ningún nodo.

## 9. Alcance y limitaciones de la medición

- Medición hecha en un **k3s de un nodo**: demuestra la tolerancia a la caída de un **pod**. El reparto de
  las réplicas entre nodos distintos (`podAntiAffinity`) y la tolerancia a la caída de un **nodo** pertenecen
  al C3 y se observan en el cluster multinodo del equipo.
- La base de Pagos no tiene standby: si cae PostgreSQL Pagos, el escenario no cubre esa falla (limitación
  conocida, decisión del equipo).
- Parámetros de la prueba: 1 petición cada 0,2 s a `/health`; pod eliminado hacia la mitad de cada corrida;
  tres corridas por fase.

## 10. Relación con el límite de rendimiento (la rodilla)

La prueba de desempeño integrada del Prototipo 4 (`documentation/prototipo4/t4-14-performance/`) sitúa la
**rodilla de la curva entre 200 y 400 usuarios**: hasta 200 la capacidad crece (≈317 req/s, p95 ≈0,5 s) y a
400 ya no sube (cae a ≈277 req/s) mientras la latencia p95 se triplica (≈1,8 s). Ese análisis apunta a
**Pagos y su PostgreSQL (`postgres-pagos`)** como el cuello de botella más probable, no al servicio de
Usuarios (que se descartó escalándolo sin que la curva se moviera).

Esto encaja con la limitación documentada de C1: el Hot Spare pone **3 réplicas activas de la API de Pagos**,
pero las tres comparten una **única instancia de PostgreSQL Pagos** (secciones 4, 7 y 9). Por eso C1 mejora la
**disponibilidad** —elimina el punto único de falla del *servicio* y el arranque en frío ante la caída de un
pod— pero **no corre la rodilla**: añadir réplicas de la API no aumenta la capacidad cuando el límite está en
la base de datos compartida. Disponibilidad y capacidad son atributos distintos: C1 ataca la primera, no la
segunda.

En consecuencia, el siguiente paso para subir la rodilla no es más réplicas de Pagos, sino actuar sobre la
base: replicar `postgres-pagos` (primaria/réplica de lectura) o moverla a un nodo menos cargado, y repetir la
medición. Queda como trabajo futuro, fuera del alcance de C1 (que es confiabilidad, no rendimiento).

## 11. Reproducir la prueba

```bash
# requiere un k3s con el namespace polebet, los Secrets de Pagos y PostgreSQL Pagos
# una sola corrida antes/despues:
KUBECONFIG=~/.kube/config documentation/prototipo4/c1-hot-spare/medir-antes-despues.sh
# tres corridas con promedio:
KUBECONFIG=~/.kube/config documentation/prototipo4/c1-hot-spare/medir-3-corridas.sh
```

Las salidas crudas de las tres corridas están en
`documentation/prototipo4/c1-hot-spare/despues/salidas/multi/` (`c1-antes-carga.txt`,
`c1-despues-carga.txt`, …, y `tabla-3-corridas.txt`).
