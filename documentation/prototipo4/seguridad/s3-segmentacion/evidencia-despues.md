# Seguridad S3 — Network Segmentation en Kubernetes · Evidencia del *después*

**Rama:** `p4/k8s-base`

**Estado capturado:** NetworkPolicy aplicadas sobre el namespace `polebet`

> El "antes" es el del P3 (tag `p3-final`): el sistema **ya segmentado** en Docker
> Compose,
> [`documentation/prototipo3/escenario-3-segmentacion/despues/`](../../../prototipo3/escenario-3-segmentacion/despues/evidencia-despues.md).
> Aquí solo va el "después" sobre Kubernetes, que reproduce esa misma segmentación con
> NetworkPolicy. Todos los comandos son de solo lectura.

Los comandos del P3 usaban `docker exec arqui_<servicio>`; en el P4 pasan a
`kubectl -n polebet exec deploy/<servicio> --`.

---

## 0. Las políticas aplicadas

```bash
kubectl -n polebet get networkpolicy
```

**Resultado esperado:** `default-deny-ingress`, `default-deny-egress`, `allow-dns`,
`allow-egress-interno`, `ingestor-egress-internet` y una política por servicio.

![NetworkPolicy aplicadas](img/00-networkpolicies.png)

---

## A. Violaciones de alcance: ahora las corta la NetworkPolicy

Las mismas violaciones del *antes* (sección A del P3) ahora no conectan. CoreDNS
resuelve el nombre, pero la NetworkPolicy corta la conexión: **`Connection refused`**,
no `bad address`. El controlador de red de k3s (kube-router) hace *reject* del
paquete, así que `wget` falla de inmediato con `can't connect ... Connection refused`
y sale con código 1, en vez de quedarse esperando hasta el timeout.

### A1. Gateway → consola de RabbitMQ (`:15672`)

```bash
kubectl -n polebet exec deploy/gateway -- wget -T 3 -qO- http://rabbitmq:15672
```

**Resultado esperado:** ✅ `Connection refused` — el Gateway no alcanza RabbitMQ.

![Gateway no alcanza RabbitMQ](img/01-gateway-rabbitmq.png)

### A2. Gateway → Pagos (`:8000/health`)

```bash
kubectl -n polebet exec deploy/gateway -- wget -T 3 -qO- http://pagos:8000/health
```

**Resultado esperado:** ✅ `Connection refused` — el Gateway no alcanza Pagos.

![Gateway no alcanza Pagos](img/02-gateway-pagos.png)

### A3. Front → Orquestador (`:8081/health`)

El Front solo debe hablar con el Gateway (8080).

```bash
kubectl -n polebet exec deploy/front -- wget -T 3 -qO- http://orquestador:8081/health
```

**Resultado esperado:** ✅ `Connection refused`.

![Front no alcanza Orquestador](img/03-front-orquestador.png)

### A4. Front → Usuarios (`:8001/health`)

```bash
kubectl -n polebet exec deploy/front -- wget -T 3 -qO- http://usuarios:8001/health
```

**Resultado esperado:** ✅ `Connection refused`.

![Front no alcanza Usuarios](img/04-front-usuarios.png)

### A5. Base de datos → Internet (bloqueada)

El egress solo deja salir al Ingestor; una base no debe alcanzar Internet.

```bash
kubectl -n polebet exec statefulset/postgres-usuarios -- timeout 6 sh -c 'wget -T 5 -qO- https://github.com' 2>&1 || echo "sin salida (bloqueada)"
```

**Resultado esperado:** ✅ sin salida — la política de egress bloquea Internet.

![Postgres sin salida a Internet](img/05-postgres-internet.png)

### A6. Un servicio que no es el Ingestor → Internet

```bash
kubectl -n polebet exec deploy/orquestador -- timeout 6 sh -c 'wget -T 5 -qO- https://api.openf1.org' 2>&1 || echo "sin salida (bloqueada)"
```

**Resultado esperado:** ✅ sin salida — solo el Ingestor sale a Internet.

![Orquestador sin salida a Internet](img/06-orquestador-internet.png)

---

## B. Enlaces legítimos: siguen funcionando

Cada enlace de la tabla "quién habla con quién" responde.

### B1. Gateway → Motor (`:8080/health`)

```bash
kubectl -n polebet exec deploy/gateway -- wget -T 3 -qO- http://motor:8080/health
```

**Resultado esperado:** ✅ `status: ok` — enlace legítimo (WebSocket).

![Gateway alcanza Motor](img/B1-gateway-motor.png)

### B2. Gateway → Orquestador / Usuarios

```bash
kubectl -n polebet exec deploy/gateway -- wget -T 3 -qO- http://orquestador:8081/health; echo
kubectl -n polebet exec deploy/gateway -- wget -S -T 3 -qO- http://usuarios:8001/internal/auth 2>&1 | grep "HTTP/"
```

**Resultado esperado:** ✅ Orquestador `ok`; `/internal/auth` responde `401`
(responde → alcanza, `auth_request`).

![Gateway alcanza Orquestador y auth](img/B2-gateway-orq-auth.png)

### B3. Orquestador → Pagos y Motor → Pagos

```bash
kubectl -n polebet exec deploy/orquestador -- wget -T 3 -qO- http://pagos:8000/health; echo
kubectl -n polebet exec deploy/motor -- wget -T 3 -qO- http://pagos:8000/health; echo
```

**Resultado esperado:** ✅ ambos `status: ok`.

![Orquestador y Motor alcanzan Pagos](img/B3-pagos.png)

### B4. DNS resuelve para todos (allow-dns)

```bash
kubectl -n polebet exec deploy/gateway -- nslookup orquestador.polebet.svc.cluster.local
```

**Resultado esperado:** ✅ resuelve a la IP del Service.

![DNS resuelve](img/B4-dns.png)

### B5. Ingestor → Internet (único backend con salida)

```bash
kubectl -n polebet exec deploy/ingestor -- wget -T 5 -qO- "https://api.openf1.org/v1/sessions?year=2023" | head -c 80
```

**Resultado esperado:** ✅ resuelve y descarga datos reales de OpenF1.

![Ingestor sale a Internet](img/B5-ingestor-internet.png)

---

## Resumen (P3 → P4)

**Violaciones cerradas** (sección A):

| # | Prueba | En Compose (P3) | En k8s (P4) | Esperado |
|---|---|---|---|---|
| A1 | Gateway → RabbitMQ `:15672` | `bad address` | `Connection refused` | Cerrar ✅ |
| A2 | Gateway → Pagos | `bad address` | `Connection refused` | Cerrar ✅ |
| A3 | Front → Orquestador | `bad address` | `Connection refused` | Cerrar ✅ |
| A4 | Front → Usuarios | `bad address` | `Connection refused` | Cerrar ✅ |
| A5 | Postgres → Internet | `SERVFAIL` | sin salida | Cerrar ✅ |
| A6 | Orquestador → Internet | n/a | sin salida | Cerrar ✅ |

**Enlaces legítimos conservados** (sección B):

| # | Prueba | En k8s (P4) | Esperado |
|---|---|---|---|
| B1 | Gateway → Motor | `status: ok` | Seguir ✅ |
| B2 | Gateway → Orquestador / `/internal/auth` | `ok` / `401` | Seguir ✅ |
| B3 | Orquestador/Motor → Pagos | `status: ok` | Seguir ✅ |
| B4 | DNS (CoreDNS) | resuelve | Seguir ✅ |
| B5 | Ingestor → Internet | descarga OpenF1 | Seguir ✅ |

El cambio frente al P3: el bloqueo pasa de `bad address` (no resolvía) a
**`Connection refused`** (CoreDNS resuelve el nombre, pero la NetworkPolicy hace que
kube-router rechace la conexión). La segmentación se mantiene y los enlaces
legítimos siguen.
