# Ingestor (Go) — HU2-16 y HU2-19

Único componente que habla con **OpenF1** y único que **escribe en MongoDB** (RNF-18).
Hace dos cosas:

1. **Descargar** una sesión de OpenF1, una sola vez, con un comando (RF-23).
2. **Servicio**: recibe por el Broker la orden de simulación y la lista de carreras
   (RF-22), y a la hora de largada **reproduce** la carrera según su tiempo de carrera.

> ⚠️ Los validadores de Mongo están en `db/mongo/init/01-init-collections.js` y ya no
> hay carrera de prueba (`02-seed-data.js` y su `2024_monza` del P1 se eliminaron: la
> carrera sale de `descargar`). Los scripts de init solo corren con el volumen vacío;
> si tu volumen viene de una versión anterior, recréalo:
>
> ```bash
> docker compose down -v && docker compose up --build -d
> ```

## Archivos

| Archivo | Responsabilidad |
| --- | --- |
| `main.go` | Arma las piezas: config, conexión a Mongo y el comando (`servicio` o `descargar`) |
| `config.go` | Variables de entorno (ver abajo) |
| `openf1.go` | Cliente de OpenF1: reintentos con espera creciente ante 429/5xx, `Retry-After`, 404 = sin datos |
| `descarga.go` | Comando `descargar`: baja la sesión y la guarda en `eventos_carrera` y `carreras` |
| `normalizar.go` | Funciones puras de la descarga: `t_carrera_ms`, vueltas, stints, ventanas, pilotos |
| `broker.go` | Consumidor de RabbitMQ (`ingestor.commands` e `ingestor.consultas`) y healthcheck |
| `simulaciones.go` | Programar una simulación (una a la vez) y listar las carreras descargadas |
| `reproduccion.go` | Monitor de simulaciones y bucle de reproducción |
| `reloj.go` | Funciones puras del reloj de carrera, el rango de cada tick y `vuelta_actual` |

## Configuración y red

| Variable | Uso |
| --- | --- |
| `MONGO_URI`, `MONGO_DB` | obligatorias siempre |
| `RABBITMQ_URL` | obligatoria solo en `servicio` (`descargar` no usa el Broker) |
| `HTTP_PORT` | healthcheck `GET /health` (8002 por defecto) |
| `OPENF1_BASE_URL` | `https://api.openf1.org/v1` por defecto |
| `OPENF1_API_KEY` | opcional: si viene, se manda `Authorization: Bearer …` (el histórico es gratis sin token) |

No publica puertos al host. Redes (escenario 3): `datos_mongo` (Mongo), `broker`
(RabbitMQ) e `ingestor_salida`, la única red sin `internal: true`: el Ingestor es el
único contenedor con salida a Internet, para descargar de OpenF1.

## Descargar una carrera

```bash
docker exec -it arqui_ingestor /app/ingestor descargar <session_key>
# ej.: 9165 = Singapur 2023, carrera. 9158 es la Práctica 1 (OpenF1 no trae /intervals de prácticas).
```

En Git Bash de Windows, antepón `MSYS_NO_PATHCONV=1` para que no reescriba `/app/...`.

- Endpoints: `/sessions`, `/drivers`, `/laps`, `/stints`, `/pit`, `/weather`, `/race_control`,
  `/position`, `/intervals` y `/location`.
- **Por tramos** (HU2-16): `/position` e `/intervals` se piden por piloto; `/location`
  (el pesado, para el visor) por piloto y en ventanas de 10 min, desde la largada
  hasta el fin de la sesión + 30 min. OpenF1 sin token permite ~30 peticiones/min:
  cuando responde 429 se espera lo que pide `Retry-After` (60 s). La carrera 9165
  tardó ~13 min (528 mil eventos) y la práctica 9158 ~9 min.
- Cada documento de `eventos_carrera` lleva `tipo` (`posicion, intervalo, vuelta, pit,
  stint, control, clima, ubicacion`), `t_carrera_ms` en la raíz (ms desde la largada,
  negativo antes) y el registro de OpenF1 tal cual en `datos.raw`.
- Los registros sin fecha se saltan y se cuentan en el log. La vuelta 1 sin
  `date_start` arranca en `t = 0`; los stints toman el `t_carrera_ms` de su vuelta
  `lap_start` (la del líder).
- **Idempotente**: lo nuevo se escribe con un `carga_id` y, solo si todo salió bien,
  se borran los eventos de cargas anteriores y se reemplaza el documento de
  `carreras`. Si OpenF1 falla tras los reintentos, se borra lo nuevo, la carrera
  anterior queda intacta y el comando sale con código ≠ 0. Si el proceso muere sin
  limpiar (p. ej. `docker restart` en plena descarga), los eventos huérfanos no se
  reproducen (no hay documento en `carreras`) y los borra la siguiente descarga buena.
- No se puede volver a descargar una carrera con una simulación programada o en curso.

## Servicio y reproducción

El contenedor arranca `/app/ingestor servicio` (`ENTRYPOINT ["/app/ingestor"]`,
`CMD ["servicio"]`).

| Cola | Mensaje (cuerpo) | Respuesta por `reply_to` |
| --- | --- | --- |
| `ingestor.commands` | `{"action":"start_simulation","race_id":"9165","minutos_anticipacion":10}` | `{"ok":true,"simulacion_id","hora_largada"}` o `{"ok":false,"error":"ya_hay_simulacion" \| "carrera_no_descargada" \| "orden_invalida" \| "error_interno"}` |
| `ingestor.consultas` | `{"action":"list_races"}` | `{"ok":true,"carreras":[{carrera_id, nombre, circuito, temporada, total_vueltas, hora_largada, estado, pilotos}]}` o `{"ok":false,"error":"error_interno"}` |

`correlation_id` y `reply_to` van en las propiedades AMQP. Las dos colas son durables;
los mensajes se procesan de a uno (prefetch 1) y se confirman (ack) después de
responder. Un JSON inválido o una `action` que no corresponde a la cola responde
`orden_invalida`. `minutos_anticipacion` va de 1 a 120; la orden acepta además
`t_inicio_ms` opcional (≥ 0, 0 por defecto), que Admin no manda.

- La orden crea en `simulaciones` un documento `programada` con
  `hora_largada = ahora + minutos_anticipacion` y el `t_inicio_ms` de la orden. Se rechaza si ya
  hay una `programada` o `en_curso` (RF-22).
- Cada segundo, el monitor pasa la siguiente simulación vencida de `programada` a
  `en_curso` con `iniciada_en` en una sola operación (`FindOneAndUpdate`).
- **Reloj**: `t = t_inicio_ms + (ahora − iniciada_en)`. Cada 200 ms se marca
  `emitido_en` y `simulacion_id` en los eventos con `t_carrera_ms` en `(t_anterior, t]`
  (el primer tick emite todo lo previo a la largada). Sin offsets aleatorios: la misma
  carrera con el mismo `t_inicio_ms` da la misma secuencia (RNF-20).
- Cada segundo se actualizan en la simulación `t_carrera_ms`, `vuelta_actual` (la vuelta
  más alta empezada, la del líder), `total_vueltas` y `latido_en`, y `latido_en` en
  `reproducciones` (la leen los workers del P1 que siguen en el Motor).
- Al pasar el último dato: `finalizada` con `terminada_en`. Si el Ingestor se detiene o
  se reinicia con una en curso, queda `fallida` con `motivo_fallo` (RNF-16); si Mongo
  falla más de 30 s seguidos, también.

## Probar con Admin (por el Gateway, `/api/admin/`)

Admin exige el token de un administrador (HU2-17); cómo obtenerlo en `$AUTH` (y la CA en `$CA`) está en
[`../admin/README.md`](../admin/README.md#rutas).

```bash
curl -s --cacert $CA https://localhost/api/admin/carreras -H "$AUTH"
curl -s --cacert $CA -X POST https://localhost/api/admin/simulacion -H "$AUTH" -H 'Content-Type: application/json' \
  -d '{"race_id":"9165","minutos_anticipacion":1}'      # 200; otra vez → 409; carrera no descargada → 404
```

Seguir la simulación en Mongo:

```bash
docker exec -it arqui_mongo mongosh -u arqui -p arqui_pass --authenticationDatabase admin apuestas_db \
  --eval 'db.simulaciones.find({}, {estado:1, t_carrera_ms:1, vuelta_actual:1, total_vueltas:1, latido_en:1})'
```

## Tests

```bash
gofmt -l . && go vet ./... && go test ./...
```

Cubren el reloj (incluido el bug de `iniciada_en` reiniciada en cada tick), el rango de
cada tick, `vuelta_actual`, el cálculo de `t_carrera_ms`, los stints de la vuelta 1, los
pilotos con nulos y el rechazo de una segunda simulación.
