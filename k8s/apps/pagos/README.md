# k8s/apps/pagos/ — Pagos en Kubernetes (T4-05, y después C1)

Manifiestos de Pagos, su consumidor AMQP y su base (Guillermo). Las reglas generales están en `k8s/README.md`.

| Archivo | Objetos | Réplicas | Dónde corre |
|---|---|---|---|
| `deployment.yaml` | Deployment `pagos` (API HTTP, puerto 8000) | 1 (3 en el C1) | Sin fijar: es de lo replicado |
| `service.yaml` | Service `pagos` (`ClusterIP`, 8000) | — | — |
| `consumer-deployment.yaml` | Deployment `pagos-consumer` (`Recreate`, sin Service) | 1 | Nodo servidor |
| `postgres-pagos.yaml` | Service headless + StatefulSet `postgres-pagos` (5432) | 1 | Nodo servidor |

Pagos y el consumidor usan la misma imagen (`polebet2e/polebet-pagos:p4`) con otro comando, como en el compose.

Todos los Deployments llevan:

- tolerancia de 30 s para `not-ready` y `unreachable` (C3);
- `automountServiceAccountToken: false`;
- usuario sin privilegios (`runAsNonRoot`, uid 10001) y `allowPrivilegeEscalation: false`.

Además, Pagos tiene:

- `startupProbe` contra `/health` (hasta ~90 s): cubre el arranque. Pagos espera a PostgreSQL hasta 60 s
  (`wait_for_db`) antes de escuchar; hasta que esta sonda tiene éxito, la liveness y la readiness no corren,
  así que un arranque lento (la base aún creándose en el primer despliegue) no reinicia el pod. Sin ella, la
  liveness mataba el pod en bucle (`CrashLoopBackOff`), como se vio en la prueba local del C1;
- `readinessProbe` y `livenessProbe` contra `/health`, que responde 503 si PG Pagos no contesta. La liveness
  tiene margen (6 fallos) para no reiniciarlo por una caída corta de la base;
- `preStop` de 5 s: el pod sale de los EndpointSlices antes de detenerse, así que un borrado no le cuesta
  errores al cliente (evidencia del C1).

El consumidor no escucha ningún puerto, así que no tiene probes HTTP. Termina en un segundo con SIGTERM.

## Lo que espera de otros

**Nodo servidor (T4-01, Tomás).** `kubectl label node <servidor> polebet/nodo=servidor`.

**Secrets (T4-03, William).** Los nombres los propone este README; si `scripts/k8s-secretos.sh` usa otros, se
cambian aquí y en los manifiestos. Las llaves son los nombres de las variables de entorno (`envFrom`), como en
`k8s/apps/README.md`. Cada Secret entra solo al pod que lo usa (escenario 4 del P3).

| Secret | Llaves | Lo monta | Origen en el `.env` |
|---|---|---|---|
| `pagos-env` | `DATABASE_URL`, `TOKEN_DESDE_ORQUESTADOR`, `TOKEN_DESDE_MOTOR` | pagos | `DATABASE_URL` como en el compose, con `postgres-pagos:5432`; `TOKEN_ORQUESTADOR_PAGOS`; `TOKEN_MOTOR_PAGOS` |
| `pagos-consumer-env` | `DATABASE_URL`, `RABBITMQ_URL` | pagos-consumer | El mismo `DATABASE_URL`; `amqp://<user>:<pass>@rabbitmq:5672/` |
| `postgres-pagos` | `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB` | postgres-pagos | `PAGOS_DB_USER`, `PAGOS_DB_PASSWORD`, `PAGOS_DB_NAME` |

El consumidor no recibe tokens de servicio, y Pagos no recibe ningún token que no sea de sus dos llamadores.
`TOKEN_HACIA_PAGOS` del Orquestador debe ser igual a `TOKEN_ORQUESTADOR_PAGOS`, y el del Motor igual a
`TOKEN_MOTOR_PAGOS`. Si los dos tokens de Pagos faltan o son iguales, Pagos no arranca (queda en
`CrashLoopBackOff` y el log dice qué falta): es a propósito.

Mientras `scripts/k8s-secretos.sh` no esté en `main`, para probar en un k3s propio (desde la raíz del repo,
con el `.env` cargado: `set -a; . ./.env; set +a`):

```bash
PAGOS_DB="postgresql+psycopg://$PAGOS_DB_USER:$PAGOS_DB_PASSWORD@postgres-pagos:5432/$PAGOS_DB_NAME"
kubectl -n polebet create secret generic postgres-pagos \
  --from-literal=POSTGRES_USER="$PAGOS_DB_USER" \
  --from-literal=POSTGRES_PASSWORD="$PAGOS_DB_PASSWORD" \
  --from-literal=POSTGRES_DB="$PAGOS_DB_NAME"
kubectl -n polebet create secret generic pagos-env \
  --from-literal=DATABASE_URL="$PAGOS_DB" \
  --from-literal=TOKEN_DESDE_ORQUESTADOR="$TOKEN_ORQUESTADOR_PAGOS" \
  --from-literal=TOKEN_DESDE_MOTOR="$TOKEN_MOTOR_PAGOS"
kubectl -n polebet create secret generic pagos-consumer-env \
  --from-literal=DATABASE_URL="$PAGOS_DB" \
  --from-literal=RABBITMQ_URL="amqp://$RABBITMQ_USER:$RABBITMQ_PASSWORD@rabbitmq:5672/"
```

Las variables que no son secretas van en el `env:` de `deployment.yaml`, con los valores del `.env.example`
(`COP_PER_TOKEN` y los `EVENT_*`). Si alguien cambia uno en su `.env`, lo cambia también aquí.

## Aplicar

En el orden de `k8s/README.md` (namespace, secretos, datos, apps, red). Solo Pagos:

```bash
kubectl apply -f k8s/apps/pagos/
kubectl -n polebet get pods -l 'app in (pagos,pagos-consumer,postgres-pagos)' -o wide
kubectl -n polebet get endpoints pagos
```

Todo está bien cuando los tres pods quedan `1/1 Running`, el consumidor y la base están en el servidor, y
`endpoints pagos` muestra una IP. Mientras la base arranca, Pagos espera hasta 60 s (`DB_CONNECT_RETRIES`);
si tarda más, el pod se reinicia una vez y sigue solo.

## Comprobar

```bash
# Pagos responde y ve su base (desde un pod que tiene permitido llamarlo)
kubectl -n polebet exec deploy/orquestador -- wget -qO- http://pagos:8000/health
# {"service":"pagos","status":"ok","postgres":true}

# Sin token, las rutas internas responden 401 (escenario 4)
kubectl -n polebet exec deploy/orquestador -- wget -qO- http://pagos:8000/internal/wallets/x
# wget: server returned error: HTTP/1.1 401 Unauthorized

# Qué token tiene cada pod (solo los nombres; caso D1 del escenario 4)
kubectl -n polebet exec deploy/pagos -- sh -c 'env | grep -oE "^TOKEN_[A-Z_]+" | sort'
kubectl -n polebet exec deploy/pagos-consumer -- sh -c 'env | grep -oE "^TOKEN_[A-Z_]+" | sort'   # ninguno

# El consumidor escucha la cola del administrador
kubectl -n polebet logs deploy/pagos-consumer | grep 'escuchando en admin.consultas'

# Sin mapa de la API
kubectl -n polebet exec deploy/orquestador -- wget -S -qO- http://pagos:8000/docs 2>&1 | grep HTTP/   # 404
```

## Limitaciones conocidas

- **PG Pagos es una sola instancia** (decisión 1 del roadmap): punto único de falla, sin standby. Con el
  almacenamiento local de k3s queda atada al servidor, que el C3 nunca tumba.
- **Pagos crea las tablas que faltan al arrancar** (`init_db`). Tres réplicas que arranquen a la vez contra una
  base vacía pueden chocar; por eso el C1 parte de una réplica con la base ya creada y luego escala a 3.
