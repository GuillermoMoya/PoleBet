# C2 Service Discovery — evidencia antes (Docker Compose)

Se toma en **Docker Compose**, porque es el estado del que partimos (roadmap, T4-10). Si el computador también
corre k3s, detener k3s antes (`sudo systemctl stop k3s`) para liberar los puertos 80 y 443 (roadmap, M7).

## Cómo correrla

Con el sistema arriba (`docker compose up -d`) y desde la raíz del repo:

```bash
documentation/prototipo4/c2-service-discovery/antes/evidencia.sh
# En Windows (Git Bash), si curl se queja de la revocación del certificado:
CURL_OPTS=--ssl-no-revoke documentation/prototipo4/c2-service-discovery/antes/evidencia.sh
```

El script corre los comandos de abajo, guarda cada salida en `salidas/` y deja el sistema como estaba.
Además de los `.txt`, tomar captura de pantalla de los pasos 2 y 4.

## Los comandos y lo que se espera ver

Cada petición es `POST /api/registro` con un cuerpo que no es JSON (`-d 'x'`). El Orquestador la rechaza con
**400** sin llamar a otros servicios, así que mide solo el camino Gateway → Orquestador y no crea cuentas.

| # | Comando | Se espera | Qué muestra |
|---|---|---|---|
| 1 | `docker compose ps` | Un contenedor por servicio, todos en el mismo host | El punto de partida |
| 2 | `docker compose up -d --no-deps --scale orquestador=2 orquestador` | Error: el nombre `arqui_orquestador` ya está en uso | Con `container_name` fijo no hay réplicas que descubrir |
| 3 | `curl --cacert services/gateway/certs/ca.crt -X POST -d 'x' https://localhost/api/registro` | `400` | El camino funciona con el Orquestador arriba |
| 4 | `docker stop arqui_orquestador` y la misma petición, 5 veces | `502` las 5 veces | Nadie retira la instancia caída: el Gateway sigue mandándole tráfico |
| 5 | `docker start arqui_orquestador` | Vuelve a `400` | La única recuperación es manual |

## Conclusión del antes

- **No hay registro de instancias:** el nombre `orquestador` es un solo contenedor.
- **No hay retiro automático:** con la instancia caída, el cliente recibe 502 hasta que alguien la arranca.
- **No se puede escalar:** `--scale` falla por `container_name`.

## Archivos

| Archivo | Paso |
|---|---|
| `salidas/01-compose-ps.txt` | 1 |
| `salidas/02-scale-orquestador.txt` | 2 |
| `salidas/03-peticion-arriba.txt` | 3 |
| `salidas/04-stop.txt`, `salidas/05-peticiones-caido.txt` | 4 |
| `salidas/06-start.txt` | 5 |
