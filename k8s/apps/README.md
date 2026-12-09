# k8s/apps/ — aplicaciones de PoleBet en Kubernetes (T4-04)

Manifiestos de Front, Orquestador, Usuarios, Admin, Motor e Ingestor (Misael). Pagos y el Gateway van en
`pagos/` y `gateway/` (Guillermo). Las reglas generales están en `k8s/README.md`; aquí va lo que hace falta
para que estos seis arranquen.

## Qué hay en cada carpeta

| Carpeta | Objetos | Réplicas | Dónde corre |
|---|---|---|---|
| `front/` | Deployment, Service `front`, Service headless `front-headless` | 1 (el D1 la escala) | Repartido con `podAntiAffinity` |
| `orquestador/` | Deployment, Service `orquestador`, Service headless `orquestador-headless` | 1 (el D1 la escala) | Repartido con `podAntiAffinity` |
| `usuarios/` | Deployment, Service | 1 | Nodo servidor |
| `admin/` | Deployment, Service | 1 | Nodo servidor |
| `motor/` | Deployment (`Recreate`), Service | 1 | Nodo servidor |
| `ingestor/` | Deployment (`Recreate`), Service | 1 | Nodo servidor |

Todos los Deployments llevan:

- `readinessProbe` y `livenessProbe` contra el `/health` de cada servicio. En Usuarios y el Motor, `/health`
  responde 503 si su base no contesta. La readiness los saca del Service y la liveness tiene más margen
  (6 fallos) para no reiniciarlos por una caída corta de la base.
- `tolerations` de 30 s para `not-ready` y `unreachable` (C3).
- `preStop` de 5 s en los que reciben tráfico HTTP: el pod sale de los EndpointSlices antes de que el
  proceso se detenga, y un borrado no le cuesta errores al cliente (C2).
- `automountServiceAccountToken: false`, porque ninguna app llama al API de Kubernetes.

El Motor y el Ingestor usan `strategy: Recreate`. Con `RollingUpdate` habría dos instancias a la vez durante
una actualización: dos Motores con los mismos workers de mercados, o dos Ingestores consumiendo las mismas
órdenes del Broker.

## Lo que esperan de otros

**Nodo servidor (T4-01, Tomás).** Lo que tiene una réplica va con `nodeSelector: {polebet/nodo: servidor}`.
Se marca el servidor una sola vez:

```bash
kubectl label node <nombre del servidor> polebet/nodo=servidor
```

En un k3s de un solo nodo (plan B o pruebas propias) se marca ese nodo y todo funciona igual.

**Secrets y ConfigMaps (T4-03, William).** Cada Secret se monta solo en el pod que lo usa (escenario 4 del
P3). Las variables secretas entran con `envFrom`, así que **las llaves del Secret son los nombres de las
variables de entorno** del compose:

| Objeto | Tipo | Llaves | Lo monta | Origen en el `.env` |
|---|---|---|---|---|
| `usuarios-env` | Secret | `DATABASE_URL`, `JWT_SECRET`, `TOKEN_DESDE_ORQUESTADOR`, `ADMIN_EMAIL`, `ADMIN_PASSWORD` | usuarios | `DATABASE_URL` se arma como en el compose, con `postgres-usuarios:5432`; `TOKEN_DESDE_ORQUESTADOR` = `TOKEN_ORQUESTADOR_USUARIOS` |
| `orquestador-env` | Secret | `TOKEN_HACIA_USUARIOS`, `TOKEN_HACIA_PAGOS`, `TOKEN_HACIA_MOTOR` | orquestador | `TOKEN_ORQUESTADOR_USUARIOS`, `_PAGOS`, `_MOTOR` |
| `admin-env` | Secret | `RABBITMQ_URL` | admin | `amqp://<user>:<pass>@rabbitmq:5672/` |
| `motor-env` | Secret | `MONGO_URI`, `TOKEN_DESDE_ORQUESTADOR`, `TOKEN_HACIA_PAGOS` | motor | `MONGO_URI` como en el compose, con `mongo:27017`; `TOKEN_ORQUESTADOR_MOTOR`; `TOKEN_MOTOR_PAGOS` |
| `ingestor-env` | Secret | `MONGO_URI`, `RABBITMQ_URL`, `OPENF1_API_KEY` | ingestor | Igual que en el compose; `OPENF1_API_KEY` puede ir vacía |
| `identidad-privada` | Secret | `identidad_llave_privada` | usuarios, en `/run/secrets/identidad_llave_privada` | `services/usuarios/llaves/identidad.key` |
| `identidad-publica` | ConfigMap | `identidad.pub` | orquestador y motor, en `/etc/polebet/identidad.pub` | `services/usuarios/llaves/identidad.pub` |

El Front no lleva secretos.

Mientras `scripts/k8s-secretos.sh` no esté en `main`, para probar en un k3s propio se pueden crear así
(desde la raíz del repo, con el `.env` cargado: `set -a; . ./.env; set +a`):

```bash
kubectl -n polebet create secret generic usuarios-env \
  --from-literal=DATABASE_URL="postgresql+psycopg://$USUARIOS_DB_USER:$USUARIOS_DB_PASSWORD@postgres-usuarios:5432/$USUARIOS_DB_NAME" \
  --from-literal=JWT_SECRET="$JWT_SECRET" \
  --from-literal=TOKEN_DESDE_ORQUESTADOR="$TOKEN_ORQUESTADOR_USUARIOS" \
  --from-literal=ADMIN_EMAIL="$ADMIN_EMAIL" --from-literal=ADMIN_PASSWORD="$ADMIN_PASSWORD"
kubectl -n polebet create secret generic orquestador-env \
  --from-literal=TOKEN_HACIA_USUARIOS="$TOKEN_ORQUESTADOR_USUARIOS" \
  --from-literal=TOKEN_HACIA_PAGOS="$TOKEN_ORQUESTADOR_PAGOS" \
  --from-literal=TOKEN_HACIA_MOTOR="$TOKEN_ORQUESTADOR_MOTOR"
kubectl -n polebet create secret generic admin-env \
  --from-literal=RABBITMQ_URL="amqp://$RABBITMQ_USER:$RABBITMQ_PASSWORD@rabbitmq:5672/"
kubectl -n polebet create secret generic motor-env \
  --from-literal=MONGO_URI="mongodb://$MONGO_USER:$MONGO_PASSWORD@mongo:27017/$MONGO_DB?authSource=admin" \
  --from-literal=TOKEN_DESDE_ORQUESTADOR="$TOKEN_ORQUESTADOR_MOTOR" \
  --from-literal=TOKEN_HACIA_PAGOS="$TOKEN_MOTOR_PAGOS"
kubectl -n polebet create secret generic ingestor-env \
  --from-literal=MONGO_URI="mongodb://$MONGO_USER:$MONGO_PASSWORD@mongo:27017/$MONGO_DB?authSource=admin" \
  --from-literal=RABBITMQ_URL="amqp://$RABBITMQ_USER:$RABBITMQ_PASSWORD@rabbitmq:5672/" \
  --from-literal=OPENF1_API_KEY="${OPENF1_API_KEY:-}"
kubectl -n polebet create secret generic identidad-privada \
  --from-file=identidad_llave_privada=services/usuarios/llaves/identidad.key
kubectl -n polebet create configmap identidad-publica \
  --from-file=identidad.pub=services/usuarios/llaves/identidad.pub
```

Las variables que no son secretas van en el `env:` de cada Deployment, con los mismos valores del
`.env.example` (`JWT_EXPIRE_MINUTES`, `MONGO_DB`, ventanas del mercado, fichas del torneo…). Si alguien cambia
uno en su `.env`, lo cambia también aquí.

**Gateway (T4-04g, Guillermo).** El Front llama al SSR por `http://gateway-interno:8080`, el Service interno
del Gateway (contrato, sección 3).

## Imágenes

Las ocho imágenes propias se publican en Docker Hub con `scripts/publicar-imagenes.sh` (cuenta `polebet2e`,
etiqueta `p4`):

```bash
docker login                                   # con la cuenta del equipo
scripts/publicar-imagenes.sh                   # todas
scripts/publicar-imagenes.sh orquestador front # solo algunas
```

Los Deployments usan `imagePullPolicy: Always`: después de publicar una imagen nueva con la misma etiqueta,
`kubectl rollout restart deploy/<servicio> -n polebet` hace que el pod la vuelva a descargar.

## Aplicar y comprobar

En el orden de `k8s/README.md` (namespace, secretos, datos, apps, red). Solo estas apps:

```bash
kubectl apply -f k8s/apps/front -f k8s/apps/orquestador -f k8s/apps/usuarios \
              -f k8s/apps/admin -f k8s/apps/motor -f k8s/apps/ingestor
kubectl get pods -n polebet -o wide
kubectl get svc,endpoints -n polebet
```

Todo está bien cuando los seis pods quedan `1/1 Running`, los de una réplica en el servidor, y
`kubectl get endpoints -n polebet` muestra una IP en cada Service. Con el Gateway y los datos arriba, la app
completa responde en `https://<IP del servidor>`.
