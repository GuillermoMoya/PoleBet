# C1 — evidencia en un k3s de un nodo (prueba local, 9 de diciembre)

> **No es un punto de control oficial.** Prueba hecha por Guillermo en un k3s de un nodo dentro de WSL2
> (Ubuntu 24.04), para validar los manifiestos antes del PR. El PC1 oficial se corre en el cluster del
> equipo (varios nodos) después de la tanda 1. El reparto entre nodos (`podAntiAffinity`) no se puede ver
> con un solo nodo; lo demás del Hot Spare sí.

## Montaje

- k3s `v1.37.3+k3s1`, un nodo (`desktop-7nsehoj`), instalado con `--disable traefik`.
- Nodo etiquetado `polebet/nodo=servidor`.
- Desplegado solo lo necesario para Pagos: `namespace`, `k8s/red/` (NetworkPolicy), `postgres-pagos`,
  Pagos (3 réplicas) y el Gateway. No se levantaron los demás servicios (no hacen falta para el C1).
- Secrets de prueba (valores de desarrollo, no los del equipo): `postgres-pagos`, `pagos-env`
  (con `TOKEN_DESDE_ORQUESTADOR` y `TOKEN_DESDE_MOTOR` distintos y de 32+ caracteres).
- Imagen: la publicada `polebet2e/polebet-pagos:p4` (ver la nota de `/docs` al final).

## Resultados

### Arranque (hallazgo y corrección)

Con la configuración inicial, las 3 réplicas de Pagos quedaban en `CrashLoopBackOff`:

```
Warning  Unhealthy  kubelet  Liveness probe failed: Get "http://10.42.0.6:8000/health": connection refused
Normal   Killing    kubelet  Container pagos failed liveness probe, will be restarted
```

El `/health` dentro del pod sí respondía `{"service":"pagos","status":"ok","postgres":true}`: Pagos
arrancaba bien, pero **la `livenessProbe` (con `initialDelaySeconds: 20`) lo mataba antes de que
uvicorn escuchara**, porque `wait_for_db` espera a PostgreSQL hasta 60 s y en el primer despliegue la
base tarda (aprovisiona el disco local y descarga su imagen). Al reiniciarse entraba en `BackOff`.

**Corrección:** se añadió una `startupProbe` (`periodSeconds: 3`, `failureThreshold: 30` → hasta 90 s)
que corre antes que liveness y readiness. Hasta que tiene éxito, un arranque lento no reinicia el pod.
Se quitó el `initialDelaySeconds` de la liveness. Tras el cambio:

```
NAME                     READY   STATUS    RESTARTS   AGE
pagos-7b8ff5b9d5-cgpzz   1/1     Running   0          44s
pagos-7b8ff5b9d5-g8q6d   1/1     Running   0          57s
pagos-7b8ff5b9d5-hktgc   1/1     Running   0          69s
postgres-pagos-0         1/1     Running   0          12m
```

### Replicación y endpoints

```
$ kubectl -n polebet get endpointslices -l kubernetes.io/service-name=pagos ...
10.42.0.13 ready=true
10.42.0.14 ready=true
10.42.0.15 ready=true
```

Tres réplicas activas, tres endpoints listos en el Service `pagos`.

### Hot Spare: borrar un pod con las demás atendiendo

```
== endpoints listos ANTES ==            3
== borrando pagos-7b8ff5b9d5-cgpzz ==
== minimo de endpoints listos DURANTE el borrado: 2 (debe ser >=1) ==
== endpoints listos DESPUES ==          3
== pods finales ==
pagos-7b8ff5b9d5-g8q6d   1/1   Running   0   6m51s
pagos-7b8ff5b9d5-hktgc   1/1   Running   0   7m3s
pagos-7b8ff5b9d5-mprts   1/1   Running   0   36s     <- reemplazo creado por el ReplicaSet
```

El Service **nunca bajó de 2 endpoints listos**: las otras réplicas siguieron atendiendo sin corte, y
el ReplicaSet repuso la tercera. Es el comportamiento del Hot Spare (no hay arranque en frío).

### Escenario 4 (tokens por servicio) y endurecimiento

```
/internal/wallets/<id>  -> 401   (sin X-Internal-Service-Token)
tokens del pod de Pagos -> TOKEN_DESDE_MOTOR TOKEN_DESDE_ORQUESTADOR
id                      -> uid=10001 gid=10001   (usuario sin privilegios)
```

## Limitaciones de esta prueba

- **Un solo nodo:** el `podAntiAffinity` es *preferred*, así que las tres réplicas corrieron en el mismo
  nodo. El reparto entre nodos se verá en el cluster del equipo (PC1 oficial).
- **`/docs` no se pudo verificar en 404:** el cluster usó la imagen publicada `polebet2e/polebet-pagos:p4`,
  anterior a la corrección que oculta `/docs`, `/redoc` y `/openapi.json` (`docs_url=None` en
  `app/main.py`). Con la imagen vieja, `/docs` respondió 200. El código de esta rama ya lo oculta
  (verificado con la imagen local en pruebas previas: 404); quedará confirmado en vivo cuando se
  republique la imagen tras el merge.
- No se levantaron Orquestador, Usuarios, Motor ni RabbitMQ: fuera del alcance del C1.
