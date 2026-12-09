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

**Terminal 1 — carga:**
```bash
k6 run despues/k6-carga-c3.js   # o el script de carga del equipo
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

De la salida de k6 durante la caída: peticiones fallidas y duración de la
interrupción.

```bash
# Resumen de k6 (p95, errores). Guardar el JSON junto a esta evidencia.
cat despues/resultados-c3.json | tail -40   # o la salida resumida de k6
```

**Resultado esperado:** interrupción de segundos (no minutos, gracias a
`tolerationSeconds: 30`) y un número acotado de peticiones fallidas.

![Impacto medido en k6](img/04-impacto-k6.png)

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

## Qué cambia en las vistas

- **C&C:** sin cambios de componentes.
- **Despliegue:** nodos físicos (servidor y agentes k3s), Tailscale, namespace
  `polebet`; los pods reemplazan a los contenedores; en el servidor el Gateway,
  las bases y los servicios de una réplica; en los agentes, las réplicas.
