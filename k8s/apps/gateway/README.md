# k8s/apps/gateway/ — API Gateway en Kubernetes (T4-04g)

Manifiestos del Gateway (Guillermo). Las reglas generales están en `k8s/README.md`; la configuración de
Nginx y sus plantillas, en `services/gateway/README.md`.

| Archivo | Objeto | Qué hace |
|---|---|---|
| `deployment.yaml` | Deployment `gateway` | 1 réplica fijada al servidor (`polebet/nodo: servidor`), probes contra `/health` del 8080, tolerancia de 30 s, plantillas de Nginx desde el ConfigMap y certificado desde el Secret |
| `service.yaml` | Service `gateway` (`LoadBalancer`) | Publica **solo** 80 y 443 en el nodo, con `externalTrafficPolicy: Local` |
| `service-interno.yaml` | Service `gateway-interno` (`ClusterIP`) | El 8080 interno, para el SSR del Front |
| `configmap-nginx.sh` | ConfigMap `gateway-nginx` | Lo genera desde `services/gateway/*.conf` |

## Cómo llega la configuración de Nginx al pod

Los cinco `.conf` de `services/gateway/` son plantillas (roadmap, M1 y M2). El ConfigMap `gateway-nginx` se
monta en `/etc/nginx/templates` y, al arrancar, el entrypoint de la imagen oficial de Nginx los procesa con
`envsubst` y deja el resultado en `/etc/nginx/conf.d/`. El Deployment pone:

| Variable | Valor en el cluster | Por qué |
|---|---|---|
| `GATEWAY_RESOLVER` | `kube-dns.kube-system.svc.cluster.local` | En Kubernetes no existe el DNS de Docker (`127.0.0.11`) |
| `GATEWAY_SUFIJO_DNS` | `.polebet.svc.cluster.local` | El resolver de Nginx no usa los dominios de búsqueda del pod: sin el nombre completo, todo da 502 |

Solo se sustituyen las variables `GATEWAY_*`. Como la configuración viene del ConfigMap, cambiar un límite o una
ruta no exige publicar otra imagen (decisión 10 del roadmap):

```bash
# después de editar services/gateway/<archivo>.conf
k8s/apps/gateway/configmap-nginx.sh
kubectl -n polebet rollout restart deploy/gateway
```

Nadie edita el ConfigMap a mano: los `.conf` del repo son la fuente.

## Lo que espera de otros

**Nodo servidor (T4-01, Tomás).** `kubectl label node <servidor> polebet/nodo=servidor`, como el resto de pods
de una réplica.

**Puertos 80 y 443 libres en el servidor (M7).** El ServiceLB de k3s los toma en el nodo; k3s se instala con
`--disable traefik` y en el servidor no puede estar corriendo Docker Compose ni otro servidor web.

**Secret del certificado (T4-03, William).** El nombre lo propone este README; si `scripts/k8s-secretos.sh`
usa otro, se cambia aquí y en `deployment.yaml`.

| Objeto | Tipo | Llaves | Lo monta | Origen |
|---|---|---|---|---|
| `gateway-tls` | Secret | `polebet.crt`, `polebet.key` | gateway, en `/etc/nginx/certs/` (modo `0400`) | `services/gateway/certs/` (de `scripts/generar-certs.sh`) |

Solo esas dos llaves: **`ca.key` no entra a ningún Secret ni a ningún pod** (escenarios 1 y 2 del P3). Nunca se
crea con `--from-file=services/gateway/certs/`, porque metería la carpeta entera.

El certificado tiene que incluir la IP por la que se entra al servidor (Tailscale y, si se usa, la LAN); si no,
`curl --cacert` falla. Se regenera con `CERT_IPS` (T4-13.1, Juan Diego). `--forzar` también renueva la CA: los
clientes vuelven a importar `ca.crt`.

```bash
CERT_IPS="<IP Tailscale del servidor> <IP LAN del servidor>" scripts/generar-certs.sh --forzar
```

Mientras `scripts/k8s-secretos.sh` no esté en `main`, para probar en un k3s propio:

```bash
kubectl -n polebet create secret generic gateway-tls \
  --from-file=polebet.crt=services/gateway/certs/polebet.crt \
  --from-file=polebet.key=services/gateway/certs/polebet.key
k8s/apps/gateway/configmap-nginx.sh
```

## Aplicar

En el orden de `k8s/README.md` (namespace, secretos, datos, apps, red). Solo el Gateway:

```bash
k8s/apps/gateway/configmap-nginx.sh
kubectl apply -f k8s/apps/gateway/
kubectl -n polebet get pods -l app=gateway -o wide     # 1/1 Running, en el servidor
kubectl -n polebet get svc gateway gateway-interno     # gateway: EXTERNAL-IP del servidor, 80 y 443
```

Si el Service `gateway` se queda con `EXTERNAL-IP <pending>`, algún proceso del servidor ocupa el 80 o el 443
(`sudo ss -ltnp | grep -E ':(80|443) '`).

## Comprobar (lo que piden el T4-04g y el PC1 de seguridad)

Desde una máquina con `ca.crt` (`CA=services/gateway/certs/ca.crt`, `IP=<IP del servidor>`):

```bash
curl -s --cacert $CA https://$IP/health                         # {"estado":"ok","servicio":"gateway"}
curl -sI http://$IP/login | grep -iE '^HTTP|^location'          # 301 a https:// (S1)
curl -sI --cacert $CA https://$IP/ | grep -i '^server'          # Server: nginx, sin versión (S2)
curl -s --cacert $CA https://$IP/api/admin/health               # Admin por el Gateway (S2)
curl -s -o /dev/null -w '%{http_code}\n' --cacert $CA https://$IP/api/billetera   # 401 sin sesión

kubectl -n polebet exec deploy/gateway -- ls /etc/nginx/certs   # solo polebet.crt y polebet.key
kubectl -n polebet exec deploy/gateway -- nginx -T | grep -E 'resolver|set \$'   # nombres completos
kubectl -n polebet get svc                                      # solo gateway es LoadBalancer (S2)

# IP real del cliente (S5): la IP de la máquina que hizo los curl, no la del nodo ni 10.42.x.x
kubectl -n polebet logs deploy/gateway --tail=5
```

## Limitaciones conocidas

- **Punto único de falla.** Una réplica en el servidor, junto con el control plane y las bases (decisión 6).
  El C3 nunca tumba el servidor.
- **ServiceLB en todos los nodos.** Por defecto k3s crea los pods `svclb-gateway-*` en cada nodo con el 80 y el
  443 libres. Con `externalTrafficPolicy: Local` solo el servidor (donde corre el Gateway) atiende; en los
  agentes la conexión no llega a ningún pod. Para que solo el servidor abra esos puertos, se marca con
  `kubectl label node <servidor> svccontroller.k3s.cattle.io/enablelb=true` (con un nodo marcado, ServiceLB
  usa solo los marcados; [documentación de k3s](https://docs.k3s.io/networking/networking-services)).
- **NodePorts del LoadBalancer.** Kubernetes también le asigna al Service `gateway` dos NodePorts
  (rango 30000–32767) que llevan al mismo Gateway: el de 443 sigue siendo TLS y el de 80 redirige. Con
  `externalTrafficPolicy: Local` hay además un `healthCheckNodePort`. No abren ningún servicio interno, pero
  aparecen en `kubectl get svc` y en un escaneo de puertos del nodo, así que el S2 los explica.
- **IP real del cliente.** k3s advierte que, si el tráfico llega al nodo a través de NAT y el nodo tiene
  `--node-external-ip`, `externalTrafficPolicy: Local` no conserva la IP de origen. Por Tailscale no hay NAT,
  pero se comprueba en el log del Gateway en el PC1 (S5).
