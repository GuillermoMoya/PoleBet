# k8s/linkerd/ — Service Mesh con Linkerd (D2)

Instalación y verificación de Linkerd en el cluster del equipo para el escenario D2. Todo esto
salió del prototipo T4-08 (`documentation/prototipo4/d2-service-mesh/prototipo-t4-08/`).
Dueño: Daniel.

## Versión fijada

| Pieza | Versión |
|---|---|
| Linkerd (CLI, plano de control y Viz) | **edge-26.12.1** |
| k3s probado | v1.37.3+k3s1 (`--disable traefik`) |
| Gateway API | v1.7.0, canal standard: los CRDs que **ya trae k3s** |

Todo el equipo usa la misma edge. Las versiones stable de Linkerd ya no se publican como open source.
El CLI tiene que tener la misma versión que el plano de control (`linkerd check` lo verifica).

## Antes de empezar

- **kubectl en el servidor.** El `kubectl` de k3s lee `/etc/rancher/k3s/k3s.yaml` (de root, permisos 600)
  aunque exista `~/.kube/config`, y falla con `permission denied`. Hay que exportar la variable:

  ```bash
  mkdir -p ~/.kube && sudo cp /etc/rancher/k3s/k3s.yaml ~/.kube/config
  sudo chown $USER:$USER ~/.kube/config && chmod 600 ~/.kube/config
  echo 'export KUBECONFIG=~/.kube/config' >> ~/.bashrc
  ```

- **CLI de Linkerd**, en la máquina desde donde se maneja el cluster:

  ```bash
  curl --proto '=https' --tlsv1.2 -sSfL https://run.linkerd.io/install-edge | LINKERD2_VERSION=edge-26.12.1 sh
  echo 'export PATH=$PATH:$HOME/.linkerd2/bin' >> ~/.bashrc
  linkerd version --client      # edge-26.12.1
  ```

- **Si probaste con un k3s propio** (como en T4-08): ese k3s es un servidor de un nodo y queda
  habilitado al arranque. Antes de unirte al cluster del equipo como agente hay que desinstalarlo
  y después unirse con el script de Tomás:

  ```bash
  /usr/local/bin/k3s-uninstall.sh
  # luego: k8s/cluster/instalar-nodo.sh (T4-01)
  ```

## Orden de instalación en el cluster del equipo

```bash
# 0. CRDs de Gateway API: ya los instala k3s (helm-install-gateway-api-crd). No se aplica nada.
kubectl get crd httproutes.gateway.networking.k8s.io grpcroutes.gateway.networking.k8s.io

# 1. Prechequeo
linkerd check --pre                              # todo en verde, incluido "Gateway API CRDs are installed"

# 2. CRDs de Linkerd y plano de control
linkerd install --crds | kubectl apply -f -
linkerd install | kubectl apply -f -
linkerd check

# 3. Viz (métricas por salto)
linkerd viz install | kubectl apply -f -
linkerd viz check

# 4. NetworkPolicy de la malla (se suman a las de Tomás)
kubectl apply -f k8s/red/linkerd.yaml

# 5. ServiceProfiles (solo métricas por ruta)
kubectl apply -f k8s/linkerd/

# 6. Anotaciones en los Deployments (se agregan en el merge final, ver abajo) y rollout
kubectl -n polebet rollout restart deploy orquestador usuarios motor pagos admin

# 7. Verificación del plano de datos
linkerd check --proxy -n polebet
kubectl -n polebet get pods
```

Sobre los CRDs de Gateway API: en esta edge, `linkerd install --crds` ya no los trae (solo instala sus
10 CRDs de `policy.linkerd.io`, `serviceprofiles` y `externalworkloads`) y espera que estén instalados
aparte. k3s ya trae la v1.7.0 y `linkerd check --pre` la acepta, así que **se usan los de k3s** y no se
aplica el `standard-install.yaml` que sugiere el script del CLI. No hace falta ningún `--set`.

## Qué pods se mallan

| Deployment | ¿Se malla? | Por qué |
|---|---|---|
| `orquestador` | Sí | Llama a Usuarios, Motor y Pagos |
| `usuarios` | Sí | Recibe del Orquestador y de Admin |
| `motor` | Sí | Recibe del Orquestador y llama a Pagos |
| `pagos` | Sí | Recibe del Orquestador y del Motor (las 3 réplicas del C1) |
| `admin` | Sí | Llama a Usuarios |
| `gateway` | **No** | El balanceo del D1 tiene que poder atribuirse a Nginx. La arista Gateway → servicios queda sin mTLS y se documenta |
| `front`, `ingestor`, `pagos-consumer` | No | No tienen llamadas HTTP internas que mallar |
| Bases y RabbitMQ | No | Quedan fuera; los clientes las saltan con `skip-outbound-ports` |

Los `deployment.yaml` son de Misael (`k8s/apps/*`) y de Guillermo (`k8s/apps/pagos/`). La anotación
la agrega Daniel en el merge final (contrato, sección 4), en el `template` de los cinco Deployments:

```yaml
spec:
  template:
    metadata:
      labels:
        app: pagos
      annotations:
        linkerd.io/inject: enabled
        # Postgres, RabbitMQ, Redis y Mongo no tienen sidecar: esas conexiones salen
        # directas, sin pasar por el proxy.
        config.linkerd.io/skip-outbound-ports: "5432,5672,6379,27017"
```

Con `skip-outbound-ports`, `linkerd-init` excluye esos puertos y el proxy no ve esas conexiones. Sin la
anotación, Postgres (5432) y Redis (6379) igual funcionan porque están en los `opaquePorts` por
defecto, pero pasan por el proxy sin mTLS. RabbitMQ (5672) y Mongo (27017) no están en esa lista.

`automountServiceAccountToken: false` (como está en los Deployments de `p4/k8s-apps`) no rompe la
identidad: el injector monta su propio token proyectado (`linkerd-identity-token`, audiencia `identity.l5d.io`).

## Puertos (NetworkPolicy en `k8s/red/linkerd.yaml`)

| Regla | Pods | Puerto |
|---|---|---|
| Egress al namespace `linkerd` | mallados | TCP 8080 (identity), 8086 (destination), 8090 (policy) |
| Ingress al proxy de entrada | `usuarios` ← orquestador, admin; `motor` ← orquestador; `pagos` ← orquestador, motor | TCP 4143 |
| Ingress desde `linkerd-viz` | mallados | TCP 4191 (métricas de Prometheus) |
| Ingress desde `linkerd-viz` | — | TCP 4190 (tap): **no se abre**, el D2 no usa `linkerd viz tap` |
| Probes del kubelet | — | No necesitan regla en k3s |

Los pods mallados se eligen por la etiqueta `linkerd.io/control-plane-ns: linkerd`, que pone el
injector. Sin estas reglas, el proxy no arranca (`Init:1/2`, "Connection refused" hacia el plano de
control) o las llamadas entre pods mallados dan timeout (se bloquea el 4143).

**kube-router no corta las conexiones ya abiertas.** Una NetworkPolicy nueva o modificada solo afecta
las conexiones nuevas. Al quitar una regla en el prototipo, Prometheus siguió leyendo métricas hasta que
se reinició. Después de aplicar o cambiar políticas, para comprobarlas de verdad:

```bash
kubectl -n polebet rollout restart deploy orquestador usuarios motor pagos admin
```

## Reglas del D2

- **Viz no se expone.** Todos sus Services son `ClusterIP`. Se usa con `linkerd viz dashboard` o con
  `kubectl -n linkerd-viz port-forward svc/web 8084`. Un NodePort o LoadBalancer rompería el S2.
  Comprobación: `kubectl get svc -A | grep -vE 'ClusterIP'` debe mostrar solo el `gateway`.
- **Sin reintentos en Linkerd.** Se quedan en el código, junto al breaker del C4; si estuvieran en los
  dos lados se multiplicarían. Los ServiceProfiles de esta carpeta no llevan `isRetryable`,
  `retryBudget` ni `timeout`, y no se crean `HTTPRoute` con reintentos.
- **Los tokens del escenario 4 se quedan.** La malla autentica pods y los tokens autorizan pares de
  servicios (T4-13.4, con William).

## Pods sin sidecar sin aviso (`webhookFailurePolicy: Ignore`)

El proxy-injector se instala con `failurePolicy: Ignore`: si el injector está caído o no responde cuando
se crea un pod, el pod arranca **sin sidecar** y no sale ningún error. Después de cada despliegue o
rollout hay que verificar:

```bash
linkerd check --proxy -n polebet
kubectl -n polebet get pods
```

Con el sidecar nativo (`nativeSidecar: true` en esta edge), `linkerd-proxy` va como `initContainer` con
`restartPolicy: Always` y cuenta en `READY`: un pod mallado de un contenedor se ve `2/2`. Si uno de los
cinco Deployments mallados muestra `1/1`, quedó sin malla: se arregla con `kubectl rollout restart`.
Los logs del proxy se leen con `kubectl logs <pod> -c linkerd-proxy`.

## ServiceProfiles (solo métricas por ruta)

Sin un ServiceProfile, `linkerd viz routes` solo muestra `[DEFAULT]` vacío. Los de esta carpeta definen
las rutas internas que llaman el Orquestador, el Motor y Admin, sacadas de sus clientes
(`services/orquestador/internal/*`, `services/motor/internal/*/pagos.go`, `services/admin/app/sesion.py`):

| Archivo | Servicio |
|---|---|
| `serviceprofile-pagos.yaml` | Billetera, compras, actividad, eventos, mercados, débito, liquidación, apuestas de torneo |
| `serviceprofile-usuarios.yaml` | `/internal/users`, `/internal/users/{id}`, `/internal/auth` |
| `serviceprofile-motor.yaml` | `/internal/apuestas`, `/internal/dinamica-actual`, `/internal/posiciones`, `/internal/torneos/...` |

Los IDs van como `[^/]+` y la query string no cuenta para el match (comprobado en el prototipo).
Lo que no cae en ninguna ruta queda en `[DEFAULT]`. Si una ruta cambia en el código, se actualiza aquí.

## Comandos de evidencia del D2

```bash
kubectl -n polebet scale deploy pagos --replicas=3
linkerd viz stat deploy -n polebet                                  # éxito, RPS, p50/p95/p99 por Deployment
linkerd viz stat pod -n polebet -l app=pagos                        # reparto entre las réplicas de Pagos
linkerd viz stat deploy/pagos -n polebet --from deploy/orquestador  # el salto Orquestador → Pagos
linkerd viz routes deploy/orquestador -n polebet --to svc/pagos     # p95 por ruta (ServiceProfile)
linkerd viz edges deploy -n polebet                                 # SECURED √ en cada arista con sidecar
```
