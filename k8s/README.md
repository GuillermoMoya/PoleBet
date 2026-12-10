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
| Nodo caído | Todo Deployment de aplicación lleva `tolerations` de `tolerationSeconds: 30` para `node.kubernetes.io/not-ready` y `node.kubernetes.io/unreachable` (sin esto Kubernetes espera 5 minutos y el C3 no se ve como en el Laboratorio 8) |
| Dónde corre cada cosa | Lo que tiene **una sola réplica** va fijado al nodo servidor con `nodeSelector: {polebet/nodo: servidor}`: Gateway, las cuatro bases (PG Usuarios, PG Pagos, Mongo, Redis) y RabbitMQ (StatefulSets), Motor, Ingestor, Usuarios (salvo que el D1 lo replique), Admin y Pagos-consumer. Lo **replicado** (Orquestador, Front, Pagos) lleva el `podAntiAffinity` *preferred* del Laboratorio 8 (sección 6.1), con `topologyKey: kubernetes.io/hostname`. Así el C3 puede tumbar cualquier agente sin perder datos. El servidor se marca una vez con `kubectl label node <servidor> polebet/nodo=servidor` (T4-01); con una etiqueta en vez del hostname, los mismos YAML sirven en el cluster y en el k3s de un nodo del plan B |

## 2. Servicios, puertos y dueños

| Servicio (= nombre del Service y `app`) | Puerto | Tipo de objeto | Carpeta | Dueño |
|---|---|---|---|---|
| `gateway` | 80, 443 (`LoadBalancer`); 8080 en el Service `gateway-interno` | Deployment, 1 réplica en el nodo servidor | `apps/gateway/` | Guillermo |
| `front` | 3000 | Deployment | `apps/front/` | Misael |
| `orquestador` | 8081 | Deployment | `apps/orquestador/` | Misael |
| `usuarios` | 8001 | Deployment | `apps/usuarios/` | Misael |
| `admin` | 8003 | Deployment | `apps/admin/` | Misael |
| `motor` | 8080 | Deployment, 1 réplica | `apps/motor/` | Misael |
| `ingestor` | 8002 | Deployment, 1 réplica | `apps/ingestor/` | Misael |
| `pagos` | 8000 | Deployment (1 réplica en `p4/k8s-pagos`, 3 en el C1) | `apps/pagos/` | Guillermo |
| `pagos-consumer` | sin puerto (no lleva Service) | Deployment, 1 réplica | `apps/pagos/` | Guillermo |
| `postgres-pagos` | 5432 | StatefulSet | `apps/pagos/` | Guillermo |
| `postgres-usuarios` | 5432 | StatefulSet | `datos/` | Tomás |
| `mongo` | 27017 | StatefulSet | `datos/` | Tomás |
| `redis` | 6379 | StatefulSet | `datos/` | Tomás |
| `rabbitmq` | 5672 | StatefulSet | `datos/` | Tomás |

Notas:

- El puerto 8080 del Gateway es interno: lo usan el SSR del Front y el healthcheck. Va en `gateway-interno` (sección 3), no en el Service publicado.
- El Motor y el Ingestor se quedan con una réplica (roadmap, "Decisiones ya tomadas"), fijados al servidor como todo lo que no se replica.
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

El Service del Gateway (decisiones 5 y 6 del roadmap):

- `type: LoadBalancer`, con los puertos 80 y 443. El ServiceLB que trae k3s los publica en el nodo; por eso k3s se instala con `--disable traefik`, para que Traefik no los ocupe. El 8080 interno (HTTP plano) va en un Service `ClusterIP` aparte, `gateway-interno`, porque si fuera en el `LoadBalancer` quedaría publicado en el nodo y rompería los escenarios 1 y 2. Es la única excepción a "mismo nombre que el compose": el Deployment del Front pone `GATEWAY_URL: http://gateway-interno:8080` (solo cambia la variable, no el código).
- `externalTrafficPolicy: Local`: el Gateway ve la IP real del cliente, que necesita el rate limiting del escenario 5.
- 1 réplica, fijada al nodo servidor con `nodeSelector: {polebet/nodo: servidor}`. Se entra por `https://<IP del servidor>`, y la redirección 80 → 443 de `nginx.conf` funciona sin cambios.
- La configuración de Nginx (`services/gateway/*.conf`) se monta desde un ConfigMap generado con `kubectl create configmap --from-file`. Los `.conf` del repo siguen siendo la fuente.

**Rutas de montaje.** Los Secrets y ConfigMaps se montan en las mismas rutas que el compose, para no tocar código:

| Archivo | Ruta | Pods |
|---|---|---|
| Certificado y llave del Gateway | `/etc/nginx/certs/polebet.crt`, `/etc/nginx/certs/polebet.key` | gateway |
| Llave pública de identidad | `/etc/polebet/identidad.pub` | orquestador, motor |
| Llave privada de identidad | `/run/secrets/identidad_llave_privada` | usuarios |
| Scripts de arranque de Mongo (`db/mongo/init`) | `/docker-entrypoint-initdb.d` | mongo |

**Nginx en Kubernetes.** `nginx.conf` usa `resolver 127.0.0.11` (el DNS de Docker), y las rutas hacen `proxy_pass` con nombres cortos. El
resolver de Nginx no usa los dominios de búsqueda del pod, así que en el cluster hacen falta el DNS de k3s
(`kube-dns.kube-system.svc.cluster.local`) y los nombres completos (`<servicio>.polebet.svc.cluster.local`). Se parametrizan con las
plantillas de la imagen oficial de Nginx, para que el mismo archivo sirva en Compose y en Kubernetes (roadmap, M1 y M2; T4-04g).
Las variables son `GATEWAY_RESOLVER` y `GATEWAY_SUFIJO_DNS` (detalle en `services/gateway/README.md`).

## 4. Carpetas

| Carpeta | Contenido | Dueño | Tarea |
|---|---|---|---|
| `namespace.yaml` | Namespace `polebet` | Juan Diego | T4-00 |
| `cluster/` | Comandos de instalación de k3s y Tailscale (Laboratorio 8, sección 9.2, más `--disable traefik`), guía para unir un nodo, script de arranque | Tomás | T4-01 |
| `datos/` | PG Usuarios, Mongo, Redis, RabbitMQ | Tomás | T4-02 |
| `red/` | NetworkPolicy (escenario 3 del P3) | Tomás | T4-01, T4-13 |
| `apps/<servicio>/` | Deployment, Service y headless de cada app, salvo Pagos y el Gateway | Misael | T4-04 |
| `apps/gateway/` | Deployment, Services (`gateway` y `gateway-interno`) y ConfigMap de Nginx | Guillermo | T4-04g |
| `apps/pagos/` | Pagos, Pagos-consumer y PG Pagos | Guillermo | T4-05, C1 |

Los demás archivos compartidos:

- `services/gateway/rutas.conf` lo toca solo Michael (upstreams).
- La anotación de Linkerd en los `deployment.yaml` la agrega Daniel en el último merge.
- Las NetworkPolicy de Tomás se convierten desde la tabla "quién habla con quién" del final de `docker-compose.yml`.

Un archivo por objeto, con nombre `<tipo>.yaml`: `deployment.yaml`, `service.yaml`, `service-headless.yaml`, `statefulset.yaml`.

## 5. Imágenes

Con varios nodos, cada uno descarga las imágenes propias de PoleBet desde un registro, y ninguna imagen lleva secretos.

Registro: **Docker Hub**, como en el Laboratorio 8. Repositorios públicos `<cuenta>/polebet-<servicio>:p4`, en una cuenta del equipo
que crea Misael; el script de T4-04 construye y publica las ocho imágenes que se despliegan. Pagos y Pagos-consumer
usan la misma imagen (`polebet-pagos`).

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

Una rama por escenario a partir de `main`, en dos tandas (T4-12a y T4-12b del roadmap):

- **Tanda 1 (mié 9 – jue 10):** `p4/k8s-base` (Tomás), `p4/k8s-apps` (Misael; Guillermo en `apps/gateway/`), `p4/k8s-pagos` (Guillermo, Pagos con 1 réplica).
  Con eso el sistema completo corre en Kubernetes, y desde ese `main` salen las ramas de la tanda 2.
- **Tanda 2 (vie 11):** `p4/replicacion-pagos` (Guillermo), `p4/load-balancer` (Michael), `p4/circuit-breaker` (William),
  `p4/interoperabilidad` (Iván) y, de último, `p4/service-mesh` (Daniel).

Después de cada merge, los dueños de los escenarios de seguridad afectados los vuelven a comprobar (T4-13.1 a T4-13.5).

Las evidencias van en `documentation/prototipo4/<escenario>/antes` y `/despues` (los nombres de carpeta están en el roadmap;
la seguridad va en `documentation/prototipo4/seguridad/s<N>-<escenario>/`). Cada carpeta lleva un `README.md`
con los comandos exactos, y las salidas de las pruebas de carga van en JSON junto a las capturas.

## 8. Línea base del P3

El tag `p3-final` marca el último estado del P3 (merge del PR #60), antes de la limpieza del P1 y de la migración.
Es la referencia para volver a correr los escenarios del P3 en Kubernetes y comparar:

- **Seguridad:** los cinco escenarios (`documentation/prototipo3/` y la sección 4.1 de `p3_2e`).
- **Desempeño:** no se repite el análisis del P3 (JMeter). La prueba de desempeño del P4 es la del D1, con k6.
