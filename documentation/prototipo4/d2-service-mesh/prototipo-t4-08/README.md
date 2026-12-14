# Prototipo T4-08: Linkerd en un k3s de un nodo

Prueba en pequeño del escenario D2, antes de llevarlo a PoleBet. Corre en un k3s propio de un solo
nodo (no en el cluster del equipo), en el namespace `d2-proto`, sin imágenes de PoleBet. Estas
salidas no son la evidencia oficial del D2: esa va en `../antes` y `../despues` con PoleBet.

| Pieza | Versión |
|---|---|
| k3s | v1.37.3+k3s1, servidor de un nodo, `--disable traefik`, Fedora 44 con SELinux en Enforcing |
| Linkerd | **edge-26.12.1** (CLI, plano de control y Viz) |
| Gateway API | v1.7.0 (canal standard), los CRDs que ya trae k3s |

## Montaje

| Manifiesto | Qué es |
|---|---|
| `manifiestos/00-namespace.yaml` | Namespace `d2-proto` |
| `manifiestos/10-pagos-falso.yaml` | "Pagos falso": 3 réplicas de `traefik/whoami` en el 8000, con un log por petición |
| `manifiestos/20-cliente.yaml` | Cliente `fortio` (`app: orquestador`), que reutiliza conexiones como el `http.Client` de Go |
| `manifiestos/30-red-estilo-tomas.yaml` | NetworkPolicy con el estilo de `k8s/red/` de `p4/k8s-base` |
| `manifiestos/40-red-linkerd.yaml` | Las NetworkPolicy extra que necesita Linkerd (se suman, no se edita la 30) |
| `manifiestos/50-skip-outbound-ports.yaml` | Postgres y Redis sin malla, y un cliente mallado con `skip-outbound-ports` |
| `manifiestos/60-serviceprofile-pagos.yaml` | ServiceProfile mínimo para que `linkerd viz routes` muestre las rutas |
| `carga.sh` | `fortio load -c 2 -qps 50 -t 60s` y conteo de peticiones por réplica con `kubectl logs` |

Los Deployments llevan `automountServiceAccountToken: false`, igual que los de `p4/k8s-apps`. La malla
se activa con `kubectl patch` agregando `linkerd.io/inject: enabled` al `template` de `pagos` y de `orquestador`.

## Resultados

**Reparto por réplica** (3000 peticiones, 2 conexiones keep-alive):

| Réplica | Antes, sin malla (`01`) | Después, con malla (`05`) |
|---|---|---|
| 1 | 1501 (50,0 %) | 971 (32,3 %) |
| 2 | 1501 (50,0 %) | 989 (32,9 %) |
| 3 | 0 (0,0 %) | 1042 (34,7 %) |
| Latencia del cliente (prom. / p99) | 0,68 ms / 1,14 ms | 1,75 ms / 2,93 ms |

Sin malla, cada conexión se queda pegada a una réplica (el Service reparte por conexión) y una de las
tres no recibe nada. Con Linkerd el reparto es por petición y queda dentro de 33 % ± 5 %. La malla agrega
alrededor de 1 ms por petición en este montaje (dos proxies en el camino), y se reporta tal cual.

**mTLS** (`06`, `08`): `linkerd viz edges` muestra `SECURED √` en orquestador → pagos. El `tcpdump` del
antes (`02`) muestra la cabecera `Authorization` y el JSON en claro (token falso de prueba). El del
después muestra solo TLS hacia el 4143, y el token no aparece en la captura.

**Fallo con las NetworkPolicy de Tomás** (`03`, `04`): con la 30 sola, los pods mallados se quedan en
`Init:1/2` porque el proxy no llega a identity, destination ni policy ("Connection refused" hacia el
namespace `linkerd`). El rollout se atasca y las réplicas viejas siguen atendiendo. Con el egress al
plano de control ya arrancan, pero las peticiones fallan por timeout: el proxy cliente le habla al 4143
del servidor, no al 8000.

## Puertos confirmados

| Regla | Pods | Puerto | Para qué | ¿Necesario? |
|---|---|---|---|---|
| Egress al namespace `linkerd` | mallados | TCP 8080 | identity (certificado mTLS) | Sí: sin él el proxy no arranca |
| Egress al namespace `linkerd` | mallados | TCP 8086 | destination | Sí |
| Egress al namespace `linkerd` | mallados | TCP 8090 | policy | Sí |
| Ingress, mismos orígenes que el puerto de la app | servidores mallados | TCP 4143 | entrada del proxy (mallado → mallado) | Sí: sin él, timeout |
| Ingress desde `linkerd-viz` | mallados | TCP 4191 | métricas que lee Prometheus | Sí, para `viz stat`/`edges` (`up = 0` sin la regla) |
| Ingress desde `linkerd-viz` | mallados | TCP 4190 | `linkerd viz tap` | Solo si se usa tap. No se abre |
| Probes del kubelet | — | — | — | No hace falta regla: vienen del nodo y kube-router los deja pasar |

Lo que viene de un pod sin sidecar (en PoleBet, el Gateway) llega al puerto normal de la app, que la
política de Tomás ya permite.

## Otras comprobaciones

- `skip-outbound-ports: "5432,5672,6379,27017"` (`09`): Redis y Postgres responden, `linkerd-init`
  excluye esos puertos y el proxy no registra ninguna conexión hacia ellos, así que salen directas. Sin la
  anotación también funciona (5432 y 6379 están en los `opaquePorts` por defecto), pero pasa por el proxy
  sin mTLS. 5672 y 27017 no están en esa lista.
- `automountServiceAccountToken: false` no rompe la identidad (`10`): el injector monta su propio token
  proyectado (`linkerd-identity-token`, audiencia `identity.l5d.io`).
- Con sidecar nativo, `linkerd-proxy` es un `initContainer` con `restartPolicy: Always`, y en `READY` se
  ve 2/2. `linkerd check --proxy -n d2-proto` en verde.
- `linkerd viz routes` necesita un ServiceProfile (`60`, `11`); sin él solo muestra `[DEFAULT]` vacío.
  El ServiceProfile no lleva reintentos. Para la latencia de cada salto basta con `linkerd viz stat deploy/<destino> --from deploy/<origen>`.

## Cómo repetirlo

```bash
export KUBECONFIG=~/.kube/config PATH=$PATH:$HOME/.linkerd2/bin
kubectl apply -f manifiestos/00-namespace.yaml -f manifiestos/10-pagos-falso.yaml -f manifiestos/20-cliente.yaml
./carga.sh 01-antes-sin-malla
kubectl apply -f manifiestos/30-red-estilo-tomas.yaml
for d in pagos orquestador; do
  kubectl -n d2-proto patch deploy $d -p '{"spec":{"template":{"metadata":{"annotations":{"linkerd.io/inject":"enabled"}}}}}'
done
kubectl -n d2-proto get pods            # se quedan en Init:1/2
kubectl apply -f manifiestos/40-red-linkerd.yaml
./carga.sh 05-despues-con-malla
linkerd viz stat pod -n d2-proto
linkerd viz edges deploy -n d2-proto
kubectl delete namespace d2-proto       # limpiar
```
