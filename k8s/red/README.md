# NetworkPolicy: segmentación en Kubernetes

Convierte la segmentación por redes `internal: true` del `docker-compose.yml` en
NetworkPolicy que hace cumplir el controlador de k3s. El modelo es `default deny` de
ingress y de egress, con reglas que reabren solo lo necesario.

## Archivos

| Archivo | Contenido |
|---|---|
| `00-default-deny.yaml` | Niega ingress y egress; reabre DNS y egress interno |
| `datos.yaml` | Ingress permitido hacia las bases y RabbitMQ |
| `apps.yaml` | Ingress permitido hacia los servicios de aplicación |
| `egress.yaml` | Salida a Internet del Ingestor hacia OpenF1 |

Ingress: cada pod recibe solo de quien lo autoriza su regla. Ingestor y Pagos-consumer
no reciben tráfico, así que `default-deny` los deja sin ingress y no llevan regla propia.

Egress: cerrado por defecto para que solo el Ingestor salga a Internet. Se reabren de
forma transversal el DNS (CoreDNS, 53 UDP/TCP) y la comunicación entre pods del
namespace; el resto de la salida a Internet queda bloqueada.

## Quién puede alcanzar a quién (ingress)

| Destino | Origen permitido | Puerto |
|---|---|---|
| gateway | exterior (LoadBalancer); front (SSR) en 8080 | 80, 443, 8080 |
| front | gateway | 3000 |
| orquestador | gateway | 8081 |
| usuarios | gateway, orquestador, admin | 8001 |
| motor | gateway, orquestador | 8080 |
| pagos | orquestador, motor | 8000 |
| admin | gateway | 8003 |
| postgres-usuarios | usuarios | 5432 |
| postgres-pagos | pagos, pagos-consumer | 5432 |
| mongo | ingestor, motor | 27017 |
| redis | motor | 6379 |
| rabbitmq | admin, pagos-consumer, ingestor | 5672 |

## Salida a Internet (egress)

Solo el Ingestor, al 443 de `0.0.0.0/0` salvo los rangos internos de k3s
(pods `10.42.0.0/16`, Services `10.43.0.0/16`).

## Aplicar

```bash
kubectl apply -f k8s/red/
```

## Verificar

En Compose el DNS no resolvía (`bad address`); en Kubernetes CoreDNS sí resuelve el
nombre y es la NetworkPolicy la que corta la conexión, así que el bloqueo se ve como un
**timeout**, no como un error de resolución.

Lo segmentado debe agotar el tiempo y lo permitido debe responder:

```bash
# Segmentado (timeout):
kubectl -n polebet exec deploy/gateway -- wget -T 3 -qO- rabbitmq:15672   # timeout
kubectl -n polebet exec deploy/gateway -- wget -T 3 -qO- pagos:8000       # timeout

# Permitido (responde):
kubectl -n polebet exec deploy/gateway -- wget -T 3 -qO- orquestador:8081/health

# Salida a Internet: solo el Ingestor (443 hacia OpenF1):
kubectl -n polebet exec deploy/ingestor -- wget -T 5 -qO- https://api.openf1.org/v1/sessions
kubectl -n polebet exec deploy/orquestador -- wget -T 3 -qO- https://api.openf1.org  # timeout
```

La evidencia va en `documentation/prototipo4/seguridad/s3-segmentacion/`.
