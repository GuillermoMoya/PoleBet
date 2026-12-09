# Escenario C3 — Cluster (T4-15, C3)

**Dueño:** Tomás
**Patrón:** Cluster (k3s en varios nodos)
**Tácticas (Bass, disponibilidad):** *Active redundancy*, *Reconfiguration* (categoría **recover from faults**)
**Atributos de calidad:** Disponibilidad
**Rama de trabajo:** `p4/k8s-base`

> Contenido, por separado:
> 1. El escenario de calidad en sus seis partes (fuente, estímulo, artefacto, entorno, respuesta, medida).
> 2. El problema de la arquitectura actual, sobre las vistas C&C y de despliegue.
> 3. Evidencia antes (comandos, salidas).
> 4. La táctica y el patrón, y su implementación.
> 5. La misma prueba repetida: evidencia después.
> 6. Qué cambia en las vistas.

---

## 1. Escenario de calidad

| Parte | Valor |
|---|---|
| **Fuente** | Un nodo del cluster (hardware/SO) |
| **Estímulo** | El nodo deja de responder (se apaga, pierde red o se detiene `k3s-agent`) |
| **Artefacto** | El cluster k3s y los pods que corrían en ese nodo |
| **Entorno** | Operación normal, bajo carga |
| **Respuesta** | Kubernetes detecta el nodo `NotReady`, lo saca de servicio y reprograma sus pods en los nodos sanos; las réplicas en otros nodos siguen atendiendo |
| **Medida** | Interrupción acotada (segundos, no minutos) y número de peticiones fallidas durante la reprogramación |

---

## 2. El problema (antes)

Todo el sistema corre en un único host de Docker Compose. Ese host es un punto
único de falla: si se apaga, se cae el sistema completo.

### Sobre la vista C&C

Sin cambios de componentes: los mismos servicios lógicos. El problema no es de
componentes sino de dónde se ejecutan.

### Sobre la vista de despliegue

Un solo nodo físico ejecuta los 10 contenedores. No hay redundancia de nodo: no
existe un segundo lugar donde reprogramar un servicio si el host falla.

### Riesgo

Cualquier falla del host (energía, red, SO, kernel) tumba todo el sistema a la vez,
sin recuperación automática.

---

## 3. Evidencia antes (Compose, un solo host)

Comandos exactos y capturas en [`antes/evidencia-antes.md`](antes/evidencia-antes.md).

El sistema corre en un host; al detenerlo, la app no responde.

---

## 4. Táctica y patrón aplicados (la contramedida)

**Patrón:** Cluster. **Tácticas:** *Active redundancy* (varias réplicas activas en
nodos distintos) y *Reconfiguration* (al caer un nodo, el orquestador reprograma
sus pods en los sanos).

### Implementación

- Cluster k3s en computadores físicos del equipo: 1 servidor (control plane) y
  ≥2 agentes, unidos por Tailscale. Instalación en [`k8s/cluster/`](../../../k8s/cluster/README.md).
- Las réplicas de Orquestador, Front y Pagos se reparten entre nodos con
  `podAntiAffinity`. Lo de una sola réplica vive en el servidor.
- `tolerationSeconds: 30` en los Deployments de aplicación: al caer un nodo, sus
  pods se reprograman en ~30 s (no en los 5 min por defecto).
- Las bases de datos viven en el servidor (almacenamiento local de k3s): no se
  mueven de nodo. Por eso la demo tumba siempre un **agente** sin bases.

---

## 5. Evidencia después (k8s, caída de un nodo)

Comandos exactos y capturas en [`despues/evidencia-despues.md`](despues/evidencia-despues.md).

Con el cluster corriendo y carga activa, se detiene un agente: sus pods pasan a
`Terminating` y se recrean en otros nodos; las réplicas sanas siguen atendiendo.

**Cómo se diferencia del C1:** aquí falla un **nodo completo**; en el C1 falla un
**pod** de un solo servicio (Pagos).

---

## 6. Qué cambia en las vistas

- **Vista C&C:** sin cambios de componentes.
- **Vista de despliegue:** aparecen los nodos físicos (servidor y agentes k3s),
  Tailscale uniéndolos, el namespace `polebet`; los pods reemplazan a los
  contenedores. En el servidor viven el Gateway, las bases y los servicios de una
  réplica; en los agentes, las réplicas de Orquestador, Front y Pagos.
- **Limitación conocida:** el nodo servidor concentra el control plane, el Gateway,
  las bases y los servicios de una réplica. No se tumba en la demo y se documenta
  como el punto único de falla principal del P4.
