# Escenario C2 — Service Discovery

**Dueño:** Misael
**Atributo de calidad:** Confiabilidad (disponibilidad)
**Patrón:** Service Discovery (diapositiva "Service Discovery Pattern" de la clase de patrones de disponibilidad)
**Tácticas (Bass, disponibilidad):**

- *Ping/echo* (**detectar fallas**): el kubelet le pregunta a cada pod por su `/health` (readiness y liveness).
- *Reconfiguration* (**recuperarse de fallas › preparación y reparación**): un pod que deja de estar listo sale
  del registro y uno nuevo entra solo, sin tocar a quien llama. Es la táctica con la que la diapositiva del curso
  presenta el patrón.

**Rama de trabajo:** `p4/k8s-apps` (los manifiestos de las apps, T4-04)

> El roadmap nombra *Monitor / heartbeat* como táctica de detección. Bass distingue las dos: en *heartbeat* el
> componente avisa por su cuenta que está vivo; en *ping/echo* un monitor le pregunta y espera respuesta. Las
> probes de Kubernetes son lo segundo, así que en el documento va *Ping/echo*.

Estructura (la misma de los escenarios del P3):

1. El escenario de calidad en sus seis partes.
2. El problema de la arquitectura actual, sobre las vistas C&C y de despliegue.
3. Evidencia antes → [`antes/README.md`](antes/README.md) (Docker Compose).
4. Táctica, patrón e implementación (abajo).
5. La misma prueba después → [`despues/README.md`](despues/README.md) (Kubernetes).
6. Qué cambia en las vistas → al final de [`despues/README.md`](despues/README.md).

---

## 1. Escenario de calidad

| Parte | Valor |
|---|---|
| **Fuente** | Una falla interna: una réplica del Orquestador se cae, o el operador agrega réplicas nuevas |
| **Estímulo** | Una instancia deja de responder (o aparece una instancia nueva) mientras los jugadores usan la app |
| **Artefacto** | El registro de instancias del Orquestador y el conector Gateway → Orquestador |
| **Entorno** | Operación normal, con tráfico de jugadores entrando por el Gateway |
| **Respuesta** | La instancia caída sale sola del registro y deja de recibir tráfico; una instancia nueva entra sola cuando pasa su chequeo de salud. Nadie edita configuración ni reinicia el Gateway |
| **Medida de la respuesta** | 0 respuestas 5xx para el cliente durante el borrado de una réplica (con al menos 2 réplicas); la instancia nueva entra al registro en menos de 10 s después de quedar lista; 0 cambios manuales de configuración |

## 2. El problema (antes, en Docker Compose)

### Sobre la vista C&C

- Cada conector apunta a **un nombre fijo que es un solo contenedor**: `http://orquestador:8081` resuelve, por
  el DNS de Docker, a la IP de `arqui_orquestador` y a nada más.
- **No hay registro de instancias ni chequeo de salud en el conector.** El `healthcheck` del compose solo marca
  el contenedor como `unhealthy`: nadie saca esa instancia del camino. Si el Orquestador muere, el Gateway le
  sigue mandando peticiones y el jugador recibe **502 Bad Gateway**.

### Sobre la vista de despliegue

- Cada servicio tiene `container_name` fijo (`arqui_orquestador`, …). Docker exige nombres únicos, así que
  **no se pueden crear réplicas**: `docker compose up --scale orquestador=2` falla.
- Una instancia nueva no se anuncia sola y una caída no se retira sola: la única forma de "reconfigurar" es
  editar el compose y reiniciar.

### Riesgo

La disponibilidad del sistema depende de que cada contenedor no falle nunca. Cuando uno falla, el error llega
hasta el jugador, y el D1 (balanceo entre réplicas) ni siquiera se puede plantear porque no hay réplicas que
descubrir.

## 3. Evidencia antes

Ver [`antes/README.md`](antes/README.md). En resumen: `--scale` falla por `container_name`, y con el
Orquestador detenido el Gateway responde 502.

## 4. Táctica, patrón e implementación

**Patrón Service Discovery.** Las instancias de un servicio se registran y se retiran solas de un registro, y
quien llama las encuentra por un nombre estable en vez de una dirección fija. En Kubernetes el patrón viene
completo con la plataforma, sin agregar código ni un servidor de registro aparte:

| Pieza del patrón | En PoleBet sobre k3s |
|---|---|
| Nombre estable | El **Service** de cada app, con el mismo nombre y puerto del compose (`orquestador:8081`, `usuarios:8001`, …). Por eso ninguna URL del código cambió |
| Registro | Los **EndpointSlices** de cada Service: la lista de IPs de los pods **listos** |
| Detección (*ping/echo*) | `readinessProbe` y `livenessProbe` contra el `/health` de cada servicio. Si la readiness falla, el pod sale del EndpointSlice; si la liveness falla, el kubelet reinicia el contenedor |
| Resolución | **CoreDNS**: `orquestador` resuelve a la IP virtual del Service, y `orquestador-headless` (Service sin IP) resuelve a una IP por pod listo, que es lo que usa el `upstream` del Gateway en el D1 |
| Reconfiguración | El ReplicaSet crea el reemplazo de un pod borrado; entra al registro cuando pasa su readiness. Al escalar, las réplicas nuevas aparecen solas |

**Implementación (T4-04, `k8s/apps/`).**

- Un Deployment y un Service por app (Front, Orquestador, Usuarios, Admin, Motor, Ingestor), con readiness y
  liveness contra `/health`.
- Services headless `orquestador-headless` y `front-headless` para el balanceo del D1.
- `preStop` de 5 s: al borrar un pod, Kubernetes lo saca del EndpointSlice y a la vez le manda la señal de
  terminar. La pausa deja que el Gateway y kube-proxy dejen de mandarle tráfico antes de que el proceso se
  detenga, y así el cliente no ve errores.
- Tolerancia de 30 s a nodos caídos (para el C3) y réplicas únicas fijadas al nodo servidor (contrato de `k8s/`).

**Diferencia con los otros escenarios.** El C2 es el *registro y la resolución* de instancias. El C1 y el D1
*usan* ese registro: el C1 para tener réplicas de Pagos que se reemplazan entre sí, y el D1 para repartir carga
entre las réplicas que el registro anuncia. El C3 cubre la caída de un nodo completo.

## 5. Evidencia después

Ver [`despues/README.md`](despues/README.md): `nslookup` del Service y del headless, escalado a 3 réplicas con
los endpoints apareciendo solos, y borrado de una réplica con un bucle de peticiones que no ve errores.

## 6. Qué cambia en las vistas

Al final de [`despues/README.md`](despues/README.md).

## Limitaciones

- El registro solo detecta lo que `/health` revisa. Usuarios y el Motor revisan su base; el Orquestador no
  revisa a sus dependencias, así que una réplica con Pagos caído sigue "lista" (eso lo cubre el C4, Circuit
  Breaker).
- Con **una sola réplica**, borrar el pod sí deja al servicio sin instancias hasta que el reemplazo arranca: el
  patrón descubre instancias, no las crea. Por eso la prueba del después se hace con 3 réplicas.
- Motor, Ingestor, Usuarios y Admin siguen con una réplica en el nodo servidor (decisión del roadmap). Tienen
  Service y probes igual, pero su recuperación es un reinicio, no un cambio de instancia.
