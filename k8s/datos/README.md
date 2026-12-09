# Servicios de datos

StatefulSets y Services de las bases que no son de Pagos: Postgres Usuarios, Mongo,
Redis y RabbitMQ. Postgres Pagos va en `k8s/apps/pagos/` (Guillermo).

| Servicio | Imagen | Puerto del Service |
|---|---|---|
| postgres-usuarios | postgres:17-alpine | 5432 |
| mongo | mongo:7 | 27017 |
| redis | redis:7-alpine | 6379 |
| rabbitmq | rabbitmq:3.13-management-alpine | 5672 |

Cada Service es headless (`clusterIP: None`): un StatefulSet de una réplica con DNS
estable. El panel de RabbitMQ (15672) queda en el contenedor pero fuera del Service.

## ConfigMap de init de Mongo

`configmap-mongo-init.sh` crea el ConfigMap `mongo-init` desde `db/mongo/init/`, que el
StatefulSet de Mongo monta en `/docker-entrypoint-initdb.d`. Sin él Mongo arranca sin
las colecciones. Se ejecuta antes de aplicar los manifiestos y se reaplica si cambian
esos archivos:

```bash
k8s/datos/configmap-mongo-init.sh
```

## Dependencias

- **Secrets** (`scripts/k8s-secretos.sh`, T4-03): las credenciales se consumen con
  `envFrom.secretRef` de Secrets homónimos (`postgres-usuarios`, `mongo`, `rabbitmq`).
- **Etiqueta de nodo** `polebet/nodo=servidor`: las bases se fijan al nodo servidor.
  Se usa una etiqueta en vez de un hostname para que los mismos YAML sirvan en el
  cluster y en el k3s de un nodo. Se aplica una vez tras crear el cluster:
  ```bash
  kubectl label node <nodo-servidor> polebet/nodo=servidor
  ```

## Aplicar

```bash
k8s/datos/configmap-mongo-init.sh
kubectl apply -f k8s/datos/
kubectl get pods -n polebet -l 'app in (postgres-usuarios,mongo,redis,rabbitmq)' -o wide
```

El almacenamiento local de k3s ata cada base a su nodo: la demo de caída de nodo (C3)
se hace sobre un nodo sin bases.
