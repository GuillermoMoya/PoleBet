# Escenario C3 — Cluster · Evidencia del *antes*

**Rama:** `p4/k8s-base`

**Estado capturado:** sistema en Docker Compose, un solo host

> El "antes" del C3 se toma en Compose, en una máquina distinta del servidor de k3s
> o con k3s detenido, para no chocar con los puertos 80/443 (M7).

---

## 1. Todo corre en un mismo host

```bash
docker compose ps
```

**Resultado esperado:** los ~10 contenedores listados, todos en el mismo host.

![Todos los servicios en un host](img/01-compose-ps.png)

---

## 2. El host como punto único de falla

Al detener el stack (simula la caída del host), la aplicación deja de responder.

```bash
# Antes de detener: la app responde
curl -sk -o /dev/null -w "antes de parar -> %{http_code}\n" https://localhost/health

# Simular caída del host
docker compose stop

# Después: la app no responde (no hay a dónde reprogramar)
curl -sk -o /dev/null -w "despues de parar -> %{http_code}\n" --max-time 5 https://localhost/health || echo "sin respuesta (app caida)"
```

**Resultado esperado:** `200` antes de parar; sin respuesta después. No hay
redundancia de nodo: nada recupera el servicio automáticamente.

![La app no responde tras detener el host](img/02-compose-stop.png)

---

## Resumen

| Prueba | Resultado | Problema |
|---|---|---|
| `docker compose ps` | 10 contenedores en un host | Punto único de falla |
| `docker compose stop` + `curl` | sin respuesta | Sin recuperación automática |

La fase *después* repite la caída, pero sobre el cluster k3s: al tumbar un **agente**
los pods se reprograman en los nodos sanos y el servicio sigue.
