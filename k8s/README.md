# k8s/ — contrato del despliegue en Kubernetes (P4)

Este archivo es el contrato de la tarea T4-00 del roadmap del Prototipo 4. Fija los nombres, puertos,
etiquetas y carpetas para que cada dueño escriba sus manifiestos sin preguntarle a nadie. Si algo de
aquí tiene que cambiar, se cambia en este archivo primero y se avisa al equipo.

La base es el Laboratorio 8: k3s, Deployment + Service, `podAntiAffinity` y `kubectl apply -f`.
El balanceo con `upstream` de Nginx viene del Laboratorio 7.

## 1. Reglas generales

| Regla | Valor |
|---|---|
| Namespace | `polebet` (lo crea `namespace.yaml`). Todo manifiesto lleva `metadata.namespace: polebet` |
| Nombre del Service | El **mismo nombre del servicio en `docker-compose.yml`**. Así las URLs que ya usan los servicios (`http://pagos:8000`, `postgres-pagos:5432`, `amqp://…@rabbitmq:5672/`, …) funcionan sin tocar código |
| Puerto del Service | El **mismo puerto interno del compose** (tabla de la sección 2) |
| Etiqueta | `app: <nombre del servicio>` en el Deployment/StatefulSet, en su `template` y en el `selector` del Service, como `app: reliability-component` en el Laboratorio 8 |
| Nombre del Deployment/StatefulSet | El mismo nombre del servicio (`orquestador`, `pagos`, `mongo`, …). Así funcionan tal cual los comandos del roadmap (`kubectl scale deploy orquestador`, `kubectl get pods -l app=pagos`) |
| Tipo de Service | `ClusterIP` (el valor por defecto) para todos, salvo el Gateway (sección 3) |
| Probes | `readinessProbe` y `livenessProbe` contra el `/health` que ya existe, en el puerto de la tabla. Las bases usan el mismo comando del `healthcheck` del compose |
| Secretos | Ninguna imagen ni ningún YAML del repo lleva secretos. Van en Secrets que crea `scripts/k8s-secretos.sh` (T4-03, William) |
| Variables no secretas | ConfigMap del mismo script (T4-03) o `env:` en el Deployment, copiando los valores del compose |

## 2. Servicios, puertos y dueños

| Servicio (= nombre del Service y `app`) | Puerto | Tipo de objeto | Carpeta | Dueño |
|---|---|---|---|---|
| `gateway` | 80, 443 y 8080 (interno) | Deployment | `apps/gateway/` | Misael |
| `front` | 3000 | Deployment | `apps/front/` | Misael |
| `orquestador` | 8081 | Deployment | `apps/orquestador/` | Misael |
| `usuarios` | 8001 | Deployment | `apps/usuarios/` | Misael |
| `admin` | 8003 | Deployment | `apps/admin/` | Misael |
| `motor` | 8080 | Deployment, 1 réplica | `apps/motor/` | Misael |
| `ingestor` | 8002 | Deployment, 1 réplica | `apps/ingestor/` | Misael |
| `pagos` | 8000 | Deployment (1 réplica en el "antes", 3 en el C1) | `apps/pagos/` | Guillermo |
| `pagos-consumer` | sin puerto (no lleva Service) | Deployment, 1 réplica | `apps/pagos/` | Guillermo |
| `postgres-pagos` | 5432 | StatefulSet | `apps/pagos/` | Guillermo |
| `postgres-usuarios` | 5432 | StatefulSet | `datos/` | Tomás |
| `mongo` | 27017 | StatefulSet | `datos/` | Tomás |
| `redis` | 6379 | StatefulSet | `datos/` | Tomás |
| `rabbitmq` | 5672 | StatefulSet | `datos/` | Tomás |

Notas:

- El puerto 8080 del Gateway es interno: lo usan el SSR del Front (`GATEWAY_URL: http://gateway:8080`) y el healthcheck. Va en el Service del Gateway, pero no se expone fuera del cluster.
- El Motor y el Ingestor se quedan con una réplica (roadmap, "Decisiones ya tomadas").
- La CLI (`cli`, perfil del compose) **no se despliega**: se sigue corriendo a mano contra `https://<gateway>/api/admin`.
- El panel de RabbitMQ (15672) no va en el Service. El escenario 3 del P3 comprueba que el Gateway no lo alcanza.

## 3. Services headless y exposición

**Headless (D1 y C2).** El Gateway balancea con `upstream` de Nginx entre las réplicas del Orquestador y del Front.
Para eso, además del Service normal, existen estos dos Services con `clusterIP: None`, el mismo `selector` y el mismo puerto:

| Service headless | Selector | Puerto | Lo usa |
|---|---|---|---|
| `orquestador-headless` | `app: orquestador` | 8081 | `upstream orquestador` del Gateway (D1), `nslookup` del C2 |
| `front-headless` | `app: front` | 3000 | `upstream front` del Gateway (D1) |

Los escribe Misael junto con el Service normal, en la carpeta del servicio. El nombre completo que usa Nginx es
`orquestador-headless.polebet.svc.cluster.local`.

**Exposición.** Solo el Gateway es alcanzable desde fuera del cluster (escenario 2 del P3). Todos los demás Services son `ClusterIP`.

> **Pendiente: tipo de Service del Gateway.** El roadmap dice "solo el Gateway tiene NodePort", como el Service del
> Laboratorio 8 (`nodePort: 30080`). Pero un NodePort solo admite puertos entre 30000 y 32767, y hoy
> `nginx.conf` redirige el 80 con `return 301 https://$host$request_uri` (sin puerto). Con un NodePort
> la redirección del escenario 1 apuntaría al 443, donde no hay nadie, y `curl https://localhost` dejaría de funcionar.
> Hay que decidirlo antes de que Misael escriba `apps/gateway/`: o NodePort ajustando la redirección y la
> evidencia del escenario 1, o un Service que publique el 80 y el 443 (para eso se instala k3s con `--disable traefik`).
> Mientras tanto se usa NodePort con `nodePort: 30080` (80) y `30443` (443).

## 4. Carpetas

| Carpeta | Contenido | Dueño | Tarea |
|---|---|---|---|
| `namespace.yaml` | Namespace `polebet` | Juan Diego | T4-00 |
| `cluster/` | Comandos de instalación de k3s y Tailscale (Laboratorio 8, sección 9.2, más `--disable traefik`), guía para unir un nodo, script de arranque | Tomás | T4-01 |
| `datos/` | PG Usuarios, Mongo, Redis, RabbitMQ | Tomás | T4-02 |
| `red/` | NetworkPolicy (escenario 3 del P3) | Tomás | T4-01, T4-13 |
| `apps/<servicio>/` | Deployment, Service y headless de cada app, salvo Pagos | Misael | T4-04 |
| `apps/pagos/` | Pagos, Pagos-consumer y PG Pagos | Guillermo | T4-05, C1 |

Los demás archivos compartidos:

- `services/gateway/rutas.conf` lo toca solo Michael (upstreams).
- La anotación de Linkerd en los `deployment.yaml` la agrega Daniel en el último merge.
- Las NetworkPolicy de Tomás se convierten desde la tabla "quién habla con quién" del final de `docker-compose.yml`.

Un archivo por objeto, con nombre `<tipo>.yaml`: `deployment.yaml`, `service.yaml`, `service-headless.yaml`, `statefulset.yaml`.

## 5. Imágenes

Con varios nodos, cada uno descarga las imágenes propias de PoleBet desde un registro, y ninguna imagen lleva secretos.

> **Pendiente (decisión 5 del roadmap): GitHub Container Registry o Docker Hub.** Cuando se decida, se escribe aquí
> el prefijo de las imágenes. El script de T4-04 (Misael) construye y publica las imágenes con ese prefijo.

## 6. Cómo se aplica

Igual que en el Laboratorio 8, con `kubectl apply -f` y en este orden:

```bash
kubectl apply -f k8s/namespace.yaml
scripts/k8s-secretos.sh               # T4-03: Secrets y ConfigMaps
kubectl apply -f k8s/datos/
kubectl apply -f k8s/apps/ --recursive
kubectl apply -f k8s/red/

kubectl get pods -n polebet -o wide
```

En el servidor de k3s, `kubectl` va con `sudo` como en el laboratorio (o con el kubeconfig copiado a `~/.kube/config`).
Para no repetir `-n polebet`: `kubectl config set-context --current --namespace=polebet`.

## 7. Ramas, merges y evidencia

Una rama por escenario a partir de `main`, y este orden de merge (T4-12):

1. `p4/k8s-base` (Tomás): cluster, datos y NetworkPolicy.
2. `p4/k8s-apps` (Misael), con el Service Discovery.
3. `p4/replicacion-pagos` (Guillermo).
4. `p4/load-balancer` (Michael).
5. `p4/circuit-breaker` (William). Es código, así que puede entrar antes si está listo.
6. `p4/interoperabilidad` (Iván). Es independiente.
7. `p4/service-mesh` (Daniel), de último: toca todos los Deployments y las NetworkPolicy.

Después del paso 7 se repite la verificación de seguridad (T4-13).

Las evidencias van en `documentation/prototipo4/<escenario>/antes` y `/despues`. Cada carpeta lleva un `README.md`
con los comandos exactos, y las salidas de las pruebas de carga van en JSON junto a las capturas.

## 8. Línea base del P3

El tag `p3-final` marca el último estado del P3 (merge del PR #60), antes de la limpieza del P1 y de la migración.
Es la referencia para volver a correr los escenarios del P3 en Kubernetes y comparar:

- **Seguridad:** los cinco escenarios (`documentation/prototipo3/` y la sección 4.1 de `p3_2e`).
- **Desempeño:** las pruebas del P3, tanto las de k6 (`scripts/*.js`, `resultados/`) como las de JMeter.
