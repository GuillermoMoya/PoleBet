# Cluster k3s sobre Tailscale (T4-01, C3)

Guía para levantar el cluster del Prototipo 4: **1 servidor (control plane) + 2 o más
agentes** en computadores físicos del equipo, unidos por **Tailscale**. Se instala con
`--disable traefik` para que Traefik no ocupe los puertos 80 y 443 del Gateway (Nginx).

## Requisitos de cada nodo

- **Linux: Ubuntu 22.04 o superior.** Quien solo tenga
  Windows o macOS no aporta nodo, pero puede operar el cluster con `kubectl` remoto.
- **Tailscale** instalado y con sesión iniciada, en la misma tailnet del equipo.
- Encendido y conectado durante las pruebas y la demo.
- El **servidor** debe ser el computador más estable: si se apaga, se cae el control
  del cluster.

Hacen falta **al menos 3 nodos** (1 servidor + 2 agentes) para que el escenario C3
pueda tumbar uno y queden dos. Si no hay máquinas suficientes, se puede sumar una VM
gratuita de AWS o GCP como agente.

## Decisiones que deben estar cerradas antes de correr esto

- **Qué 3+ computadores aportan nodo** (decisión pendiente 4 de la reunión).
- Cuál es el servidor (el más estable).

Reemplaza los valores de ejemplo (`<...>`) con los reales del equipo.

---

## 1. Tailscale en todos los nodos

En cada computador (servidor y agentes):

```bash
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up
```

Anota la IP `100.x.x.x` que te asigna. Comprueba que todos se ven:

```bash
tailscale ip -4          # IP de este nodo
tailscale status         # debe listar a los demás nodos del equipo
```

Guarda las IPs en una tabla (nombre del nodo -> IP Tailscale -> rol servidor/agente).

---

## 2. Servidor (control plane)

En el nodo servidor. `TS_IP_SERVIDOR` es su IP de Tailscale.

```bash
export TS_IP_SERVIDOR=<100.x.x.x del servidor>

curl -sfL https://get.k3s.io | sh -s - \
  --disable traefik \
  --node-ip "$TS_IP_SERVIDOR" \
  --node-external-ip "$TS_IP_SERVIDOR" \
  --flannel-iface tailscale0 \
  --tls-san "$TS_IP_SERVIDOR"
```

Por qué cada bandera:

- `--disable traefik`: Traefik ocuparía 80/443; esos puertos son del Gateway (D1, S1, S2).
- `--node-ip` / `--node-external-ip`: que el nodo se anuncie con su IP de Tailscale, no
  con la de la red local.
- `--flannel-iface tailscale0`: la red de pods viaja por Tailscale, para que los pods de
  nodos distintos se vean entre sí.
- `--tls-san`: incluye la IP de Tailscale en el certificado de la API, para operar con
  `kubectl` remoto por esa IP.

### Token para unir agentes

```bash
sudo cat /var/lib/rancher/k3s/server/node-token
```

### Verificación del servidor

```bash
sudo k3s kubectl get nodes -o wide
```

El servidor debe salir en `Ready` con su IP `100.x.x.x` en la columna de IP.

### Puertos 80 y 443 libres en el servidor

El ServiceLB de k3s publica el Gateway en el 80 y el 443 del nodo servidor. Si ahí
sigue levantado el Docker Compose (u otro servidor web), el Gateway no publica. Las
evidencias en Compose (antes del C2 y del C3) se toman en otra máquina o con k3s
detenido. Comprobar que están libres:

```bash
sudo ss -ltnp '( sport = :80 or sport = :443 )'   # no debe listar nada previo a k3s
docker compose ps                                  # vacío en el servidor
```

### Etiquetar el nodo servidor

Las bases de datos y todo lo de una sola réplica se fijan a este nodo con la etiqueta
`polebet/nodo=servidor`:

```bash
kubectl label node <nodo-servidor> polebet/nodo=servidor
```

---

## 3. Agentes

En cada nodo agente. Usa el token y la IP de Tailscale del servidor.

```bash
export TS_IP_SERVIDOR=<100.x.x.x del servidor>
export TS_IP_AGENTE=<100.x.x.x de este agente>
export NODE_TOKEN=<token del paso 2>

curl -sfL https://get.k3s.io | K3S_URL="https://${TS_IP_SERVIDOR}:6443" \
  K3S_TOKEN="$NODE_TOKEN" sh -s - \
  --node-ip "$TS_IP_AGENTE" \
  --node-external-ip "$TS_IP_AGENTE" \
  --flannel-iface tailscale0
```

---

## 4. Operar el cluster con kubectl (desde cualquier máquina)

Copia el kubeconfig del servidor a tu máquina y cambia la IP interna por la de Tailscale:

```bash
# En el servidor:
sudo cat /etc/rancher/k3s/k3s.yaml
```

Pega el contenido en `~/.kube/config` (o un archivo aparte) y reemplaza
`https://127.0.0.1:6443` por `https://<TS_IP_SERVIDOR>:6443`. Luego:

```bash
kubectl get nodes -o wide
```

`T4-01 está listo cuando este comando muestra todos los nodos en Ready con IPs 100.x.x.x`.

---

## 5. Verificar que las NetworkPolicy bloquean

k3s trae el controlador que hace cumplir las NetworkPolicy, sin Calico. Las políticas de
segmentación están en `k8s/red/`; ver su README para la prueba de que el controlador
aplica las reglas de verdad.

---

## 6. Plan B de la demo (k3s de un solo nodo)

Si el día de la presentación falla la red del equipo, cualquiera con Linux levanta un
cluster de un nodo en su propio computador para correr los manifiestos:

```bash
curl -sfL https://get.k3s.io | sh -s - --disable traefik
```

Ese mismo k3s de un nodo sirve para que Guillermo (Pagos), Daniel (Linkerd) y Misael
(apps) prueben sus manifiestos sin esperar el cluster compartido ni Tailscale.

---

## Problemas conocidos

- **Pods de nodos distintos no se ven:** confirma `--flannel-iface tailscale0` en todos
  los nodos.
- **Almacenamiento local:** con el storage local de k3s, una base de datos no se puede
  mover de nodo. En la demo de C3 se tumba un nodo **sin** bases de datos; la limitación
  se documenta.
- **Resetear un nodo:** `/usr/local/bin/k3s-uninstall.sh` (servidor) o
  `/usr/local/bin/k3s-agent-uninstall.sh` (agente).
