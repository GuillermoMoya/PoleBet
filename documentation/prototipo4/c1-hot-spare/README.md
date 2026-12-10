# C1 — Replication: Hot Spare de Pagos (Guillermo)

Escenario de confiabilidad del Prototipo 4. Patrón **Replication (Hot Spare)**, táctica **Active
redundancy** (Bass, disponibilidad; el Laboratorio 8 lo llama *hot spare*). Dueño: Guillermo.

## 1. Escenario de calidad

| Parte | Descripción |
|---|---|
| Fuente | Un pod de Pagos (o el proceso dentro de él) |
| Estímulo | El pod falla o se borra mientras los jugadores compran tokens, apuestan y cobran |
| Artefacto | El servicio Pagos (API HTTP) y su Deployment en Kubernetes |
| Entorno | Operación normal, bajo carga |
| Respuesta | Las demás réplicas, que ya estaban activas, siguen atendiendo sin arranque en frío; el ReplicaSet crea un reemplazo |
| Medida | Ninguna o casi ninguna petición fallida y cero segundos sin servicio al borrar un pod (frente a los segundos de corte con una sola réplica) |

## 2. Problema sobre la arquitectura actual

En la vista C&C y de despliegue, **Pagos es una sola instancia**. Es el dueño de PostgreSQL Pagos y
lo llaman el Orquestador (billetera, compra, inscripción) y el Motor (débitos y liquidación). Si el
proceso cae, nadie puede comprar tokens, apostar ni cobrar hasta que Kubernetes levante otro pod, y
ese es un **arranque en frío**: el tiempo que tarda en descargar la imagen, iniciar uvicorn, esperar a
PostgreSQL y pasar la readiness. Durante ese hueco, cada petición a Pagos falla.

## 3. Evidencia "antes" (1 réplica)

Con `p4/k8s-pagos` aplicado (Pagos con `replicas: 1`). Comandos en
[`antes/evidencia.sh`](antes/evidencia.sh):

```bash
kubectl -n polebet get pods -o wide -l app=pagos            # un solo pod
# k6 comprando tokens sin parar contra el Gateway (https://<IP del servidor>)
# durante la prueba, en otra terminal:
kubectl -n polebet delete pod -l app=pagos
# se miden: peticiones fallidas (5xx/000) y segundos sin servicio hasta que el
# pod nuevo pasa la readiness
```

Se espera ver una ventana de errores mientras no hay ningún pod listo.

## 4. Táctica y patrón

**Active redundancy (Hot Spare)**, con la definición del Laboratorio 8:

- `replicas: 3` en el Deployment de Pagos: tres instancias activas, todas atendiendo. No hay primaria
  ni standby; cuando una falla, las otras ya estaban sirviendo tráfico.
- `podAntiAffinity` *preferred* con `topologyKey: kubernetes.io/hostname`: las réplicas se reparten
  entre nodos distintos, de modo que la caída de un nodo (C3) no se lleve todas a la vez. *Preferred*
  no bloquea el arranque si solo hay un nodo (plan B).
- El consumidor AMQP de Pagos se queda con **una** réplica: procesa la cola del administrador
  (prefetch 1) y no es parte de la ruta del juego.
- La base de Pagos sigue siendo **una sola instancia** (decisión 1 del roadmap): es el punto único de
  falla del escenario y se documenta como limitación (sin standby de PostgreSQL).

**Implementación:** `k8s/apps/pagos/deployment.yaml` pasa de `replicas: 1` a `replicas: 3` y agrega el
`podAntiAffinity`. Además, `init_db` (`services/pagos/app/db.py`) toma un `pg_advisory_xact_lock`
antes de `create_all`, para que las tres réplicas no choquen al crear las tablas la primera vez.

### Cómo se pasa del antes al después

La base se inicializa con **1 réplica** y luego se escala a 3, que es justo el paso del antes al
después (así una sola réplica crea las tablas; el advisory lock cubre además el arranque simultáneo):

```bash
kubectl -n polebet apply -f k8s/apps/pagos/     # ya con replicas: 3 en el YAML
# si se quiere reproducir el orden del laboratorio a mano:
#   kubectl -n polebet scale deploy/pagos --replicas=1   # inicializa la base
#   kubectl -n polebet scale deploy/pagos --replicas=3   # escala a Hot Spare
```

## 5. Evidencia "después" (3 réplicas)

Comandos en [`despues/evidencia.sh`](despues/evidencia.sh):

```bash
kubectl -n polebet get pods -o wide -l app=pagos     # 3 pods en nodos distintos
kubectl -n polebet get endpoints pagos               # 3 IPs en el Service
# la misma prueba de k6, borrando un pod a mitad:
kubectl -n polebet delete pod <uno de los pagos>
kubectl -n polebet get pods -w -l app=pagos          # el ReplicaSet crea el reemplazo
kubectl -n polebet get endpoints pagos               # antes, durante y después del borrado
```

Se espera: ninguna o casi ninguna petición fallida, porque las otras dos réplicas ya estaban
atendiendo; el `endpoints` pierde la IP del pod borrado y recupera la del reemplazo cuando pasa su
readiness.

## 6. Cómo se diferencia del C3

Aquí falla **un pod** de un solo servicio (Pagos). En el C3 falla **un nodo** completo y Kubernetes
reprograma todos sus pods. El C1 se ve sin tocar ningún nodo.

## 7. Qué cambia en las vistas

### Vista C&C (Guillermo, T4-16)

- El componente **Pagos (API)** pasa a dibujarse como **3 réplicas activas** (Hot Spare). El conector
  Orquestador → Pagos y Motor → Pagos llega a cualquiera de las tres (balanceo interno del Service; por
  petición cuando entre la malla del D2).
- **Pagos-consumer** sigue con **1 réplica** y su conector es solo el AMQP del Broker.
- **PostgreSQL Pagos** sigue siendo **una sola instancia**, compartida por las tres réplicas y el
  consumidor: se marca como punto único de falla.

### Vista de despliegue (Tomás, T4-15)

- 3 pods de Pagos repartidos en nodos distintos (`podAntiAffinity`); PG Pagos (un solo pod) fijado al
  nodo servidor.

### Capas y descomposición (Iván, T4-17)

- Sin cambios: la replicación no agrega módulos nuevos.

## Limitaciones conocidas

- **PG Pagos es punto único de falla** (sin standby). Con el almacenamiento local de k3s queda atada
  al servidor, que el C3 nunca tumba.
- **Evidencia pendiente de cluster.** El antes y el después se corren en el cluster del equipo (o en un
  k3s de varios nodos) en el PC correspondiente; las capturas y los JSON de k6 van en `antes/` y
  `despues/`. En un k3s de un nodo las tres réplicas corren juntas y el borrado de un pod igual
  demuestra el Hot Spare, pero sin el reparto entre nodos.
