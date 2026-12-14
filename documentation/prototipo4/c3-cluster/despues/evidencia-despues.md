# Escenario C3 — Cluster · Evidencia del *después*

**Rama:** `p4/k8s-base`

**Estado capturado:** cluster k3s (1 servidor + ≥2 agentes) unido por Tailscale

> Requiere el cluster de varios nodos del equipo (no sale en un k3s de un solo
> nodo). Se tumba siempre un **agente**, nunca el servidor.

---

## 0. El cluster y el reparto de pods

### 0a. Nodos del cluster

```bash
kubectl get nodes -o wide
```

**Resultado esperado:** servidor y agentes en `Ready`, con IPs de Tailscale
(`100.x.x.x`).

![Nodos del cluster](img/00a-nodes.png)

### 0b. Pods repartidos entre nodos

```bash
kubectl -n polebet get pods -o wide
```

**Resultado esperado:** las réplicas de Orquestador, Front y Pagos repartidas en
nodos distintos (`podAntiAffinity`); lo de una réplica, en el servidor.

![Pods repartidos entre nodos](img/00b-pods-wide.png)

---

## 1. Caída de un nodo agente

Con carga de k6 corriendo y `kubectl get pods -o wide -w` en otra terminal, se
detiene `k3s-agent` en un agente. A los ~40 s el nodo pasa a `NotReady`, sus pods
salen de los Services, y a los 30 s de tolerancia se reprograman en los demás.

**Terminal 1 — carga** (desde la raíz del repo; `BASE_URL` es el Gateway por
Tailscale):
```bash
BASE_URL=https://100.77.200.64 DURATION=180s \
  k6 run --insecure-skip-tls-verify \
  --summary-export=documentation/prototipo4/c3-cluster/despues/resultados-c3.json \
  documentation/prototipo4/c3-cluster/despues/k6-carga-c3.js
```

**Terminal 2 — observar reprogramación:**
```bash
kubectl -n polebet get pods -o wide -w
```

**Terminal 3 — en el nodo agente, simular la caída:**
```bash
sudo systemctl stop k3s-agent
```

**Resultado esperado:** el nodo pasa a `NotReady`; los pods de ese nodo pasan a
`Terminating` y se recrean en los nodos sanos; las réplicas de los otros nodos
siguen atendiendo.

![Nodo NotReady y pods reprogramados](img/01-nodo-notready.png)

---

## 2. Nodo fuera de servicio

```bash
kubectl get nodes -o wide
```

**Resultado esperado:** el agente detenido aparece `NotReady`; los demás siguen
`Ready`.

![Nodo NotReady](img/02-nodes-notready.png)

---

## 3. Línea de tiempo de la reprogramación

```bash
kubectl -n polebet get events --sort-by='.lastTimestamp' | tail -30
```

**Resultado esperado:** la secuencia nodo `NotReady` → pods en `Terminating` →
pods nuevos en `Running` en otro nodo.

![Eventos de la reprogramación](img/03-events.png)

---

## 4. Impacto medido

De la salida de k6 durante la caída: peticiones fallidas (`http_req_failed`,
`peticiones_fallidas`) y duración de la interrupción (la ventana en la que k6
reporta fallos). El resumen en pantalla al terminar k6 es la captura; el JSON
(`resultados-c3.json`, generado por `--summary-export` en el Terminal 1) queda
junto a esta evidencia.

```bash
# El resumen ya sale en pantalla al terminar k6 (Terminal 1).
# Para releerlo del JSON exportado:
cat documentation/prototipo4/c3-cluster/despues/resultados-c3.json
```

**Resultado esperado:** interrupción de segundos (no minutos, gracias a
`tolerationSeconds: 30`) y un número acotado de peticiones fallidas.

**Medido** (`resultados-c3.json`): 1801 peticiones a `/health` del Gateway a 10
req/s, **0 fallidas** durante toda la prueba (incluida la caída del agente). El
Gateway (en el servidor) siguió atendiendo con las réplicas de los nodos sanos
mientras los pods del nodo caído se reprogramaban; la interrupción no llegó a
afectar las peticiones. La reprogramación de los pods se ve en las secciones 1 a 3.

---

## 5. El nodo vuelve

```bash
# En el nodo agente:
sudo systemctl start k3s-agent

# Desde donde se opera el cluster:
kubectl get nodes -o wide          # el agente vuelve a Ready
kubectl -n polebet get pods -o wide  # recibe pods otra vez
```

**Resultado esperado:** el agente vuelve a `Ready` y el scheduler vuelve a
colocarle pods.

![El nodo vuelve a Ready](img/05-nodo-vuelve.png)

---

## Resumen (antes → después)

| Prueba | Antes (Compose) | Después (k8s) | Esperado |
|---|---|---|---|
| Caída de un host/nodo | app no responde | pods reprogramados, servicio sigue | Recuperar ✅ |
| Interrupción | indefinida (manual) | segundos (`tolerationSeconds: 30`) | Acotada ✅ |
| Recuperación del nodo | reinicio manual del stack | nodo vuelve y recibe pods | Automática ✅ |

**Limitación:** no se tumba el servidor (control plane + Gateway + bases +
servicios de una réplica). Queda documentado como el punto único de falla
principal del P4.
