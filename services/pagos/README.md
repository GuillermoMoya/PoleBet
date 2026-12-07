# Pagos (FastAPI + PostgreSQL Pagos)

Servicio dueño de PostgreSQL Pagos: billeteras, eventos, inscripciones,
mercados, apuestas y ledger. Desde el prototipo 2 no recibe tráfico del
navegador: lo llaman el Orquestador y el Motor por las rutas `/internal/*`.
Las cuentas, el login y el JWT viven en Usuarios.

Modelo de datos: `documentation/modelo-datos-p2.pdf` (el del prototipo 1 queda
en `documentation/p1/modelo-datos-pagos-p1.pdf`).

## Estructura

```
app/
├── main.py               # crea la app: lifespan (exige tokens, espera BD + crea tablas), routers
├── consumer.py           # consumidor AMQP (contenedor pagos-consumer, ver abajo)
├── core/config.py        # variables de entorno (Settings)
├── core/internal_auth.py # comparación del token de servicio
├── db.py                 # engine, SessionLocal, get_db, wait_for_db, init_db
├── deps.py               # DbSession, ServicioInterno
├── models.py             # wallets, events, event_entries, markets, bets, ledger_entries
├── schemas/              # modelos Pydantic de entrada/salida
├── routers/              # endpoints REST (registrar cada router en routers/__init__.py)
└── services/             # lógica de negocio (billetera, débito, liquidación)
tests/                    # pytest
```

## Cómo agregar una HU

1. Esquemas en `app/schemas/<tema>.py`.
2. Lógica en `app/services/<tema>.py` (recibe la `Session`).
3. Endpoints en `app/routers/<tema>.py` con
   `router = APIRouter(prefix="/internal/<tema>", dependencies=[ServicioInterno])`.
4. Agregar el router a `ROUTERS` en `app/routers/__init__.py`.

Todas las rutas `/internal/*` exigen el header `X-Internal-Service-Token` con
el token de uno de los dos servicios que llaman a Pagos (escenario 4):
`TOKEN_DESDE_ORQUESTADOR` o `TOKEN_DESDE_MOTOR` (mínimo 32 caracteres y
distintos; sin ellos la app HTTP no arranca, el consumidor AMQP no los
necesita). Sin token, con otro o con el de otro par: 401. El rol del jugador no se valida
aquí: lo valida el Orquestador con el `rol` de la identidad firmada (`X-User-Token`).

## Configuración

| Variable | Uso |
| --- | --- |
| `DATABASE_URL` | PostgreSQL Pagos (app HTTP y consumidor) |
| `TOKEN_DESDE_ORQUESTADOR`, `TOKEN_DESDE_MOTOR` | tokens de servicio aceptados (solo la app HTTP; en el compose salen de `TOKEN_ORQUESTADOR_PAGOS` y `TOKEN_MOTOR_PAGOS` del `.env`) |
| `COP_PER_TOKEN` | tasa de la compra (1000 por defecto) |
| `RABBITMQ_URL` | solo el consumidor; sin ella no arranca |
| `EVENT_BUY_IN`, `EVENT_INITIAL_CHIPS`, `EVENT_COMMISSION_PCT`, `EVENT_MIN_PLAYERS`, `EVENT_MIN_WAGER_PCT` | torneo (HU2-06, HU2-12). Por defecto 100, 1000, 10, 4 y 50 (`app/core/config.py`). El compose le pasa a Pagos `EVENT_INITIAL_CHIPS`, `EVENT_COMMISSION_PCT` y `EVENT_MIN_WAGER_PCT` desde `.env` (los mismos que recibe el Motor para el ranking); Pagos es la fuente de verdad |

## Billetera (T2-03, HU2-04)

| Endpoint | Qué hace | Respuestas |
| --- | --- | --- |
| `POST /internal/wallets` | Body `{"user_id"}` + `Idempotency-Key: wallet:{user_id}`. Crea la billetera con saldo 0 (registro, HU2-01) | 201 `{user_id, balance, cop_por_token}` · 200 ya existía (no la toca) · 400 clave distinta de `wallet:{user_id}` |
| `GET /internal/wallets/{user_id}` | Saldo y tasa | 200 `{user_id, balance, cop_por_token}` · 404 sin billetera |
| `POST /internal/purchases` | Body `{"user_id", "monto_cop"}` + `Idempotency-Key: purchase:{user_id}:{clave}`. Pago simulado (siempre aprobado), convierte con `COP_PER_TOKEN` y acredita (HU2-04) | 201 `{compra_id, tokens_acreditados, saldo, creada_en}` · 200 reenvío de la misma clave (no acredita de nuevo) · 400 clave que no es `purchase:{user_id}:…` · 404 sin billetera · 409 misma clave con otro monto · 422 monto ≤ 0, no múltiplo de la tasa o mayor a $10.000.000 |

- La llave primaria `wallets.user_id` hace la creación idempotente, aunque
  lleguen dos peticiones a la vez (`INSERT … ON CONFLICT DO NOTHING`).
- `user_id` no es llave foránea: `users` está en otra base.
- La compra guarda la clave tal cual en `ledger_entries.idempotency_key`
  (única). Lleva el `user_id` para que dos jugadores con la misma clave no
  choquen; la arma el Orquestador.
- Ledger y saldo en una sola transacción; el saldo se suma con
  `balance = balance + x` en un solo `UPDATE`.

## Actividad del jugador (HU2-03, Orquestador → Pagos)

| Endpoint | Qué devuelve |
| --- | --- |
| `GET /internal/users/{user_id}/event-entries` | eventos donde está inscrito |
| `GET /internal/users/{user_id}/bets?status=&limit=` | sus apuestas (`status` opcional; `limit` 1–100, 50 por defecto) |
| `GET /internal/users/{user_id}/ledger?limit=` | últimos movimientos de tokens (`limit` 1–50, 10 por defecto) |

Un jugador sin actividad recibe listas vacías, no 404. Las usa la página SSR
(`GET /pagina-usuario` del Orquestador).

## Eventos e inscripción (HU2-06)

| Endpoint | Quién | Qué hace |
| --- | --- | --- |
| `POST /internal/events` | Motor (HU2-07) | crea el evento (idempotente por `event_id`) |
| `GET /internal/events?status=programado,en_curso` | Orquestador | calendario (HU2-05), con nº de inscritos |
| `GET /internal/events/{id}` | Orquestador, Motor | estados, botín e inscritos |
| `GET /internal/events/{id}/markets?kind=` | Orquestador | mercados del evento (HU2-05) |
| `POST /internal/events/{id}/registrations` | Orquestador | inscribe y cobra el `buy_in` (`Idempotency-Key: event-entry:{id}:{user_id}`) |
| `GET /internal/events/{id}/registrations/{user_id}` | Orquestador | ¿está inscrito? (404 = no) |
| `POST /internal/events/{id}/start` | Motor | largada: cierra inscripciones; con pocos inscritos devuelve el `buy_in` |

Respuestas y reglas en `documentation/hu2-06-inscripcion-evento.md`.

## Apuestas individuales (Motor → Pagos)

| Endpoint | Entrada | Respuestas |
| --- | --- | --- |
| `POST /internal/debit` | `{bet_id, user_id, market_id, option, amount, multiplier, lap, idempotency_key}` + `Idempotency-Key: bet-debit:{bet_id}` | 201 `{bet_id, event_id, status, saldo, nueva}` · 200 reenvío idéntico · 400 clave inválida · 404 billetera o mercado inexistente · 409 contenido distinto para el ID/clave, o ya apostó en ese mercado · 422 saldo insuficiente |
| `POST /internal/settlements` | `{bet_id, result: "won"\|"lost", idempotency_key}` + `Idempotency-Key: bet-settlement:{bet_id}` | 201 `{bet_id, status, payout, saldo, nueva}` · 200 reenvío idéntico · 400 clave inválida · 404 apuesta inexistente · 409 ya liquidada con otro resultado · 422 apuesta de torneo |

- El débito descuenta de `wallets`, crea la apuesta (`mode = individual`,
  `event_id` del mercado) y escribe `debit` en el ledger en una transacción
  (RNF-11). El `UPDATE` atómico `balance >= monto` impide que dos apuestas
  simultáneas gasten el mismo saldo.
- `market_id` es un `markets.id`: el mercado tiene que existir en Pagos.
- Una sola apuesta por usuario y mercado: restricción única `(user_id, market_id)`.
- La liquidación paga monto × multiplicador si acertó (incluye lo apostado,
  RF-14), truncado a tokens enteros, y escribe `settle`. Si falló escribe
  `settle` con 0 tokens: la clave única impide liquidar dos veces.
- El mercado tiene que estar `abierto` (RNF-19). Se lee con `FOR SHARE` en la
  misma transacción del débito, así que un `/close` simultáneo espera. Si no
  está abierto: 409 con `detail = {"codigo": "mercado_cerrado", "mensaje"}`.
  Un reenvío idéntico de una apuesta ya hecha sigue siendo 200 aunque el
  mercado ya haya cerrado.
- Las apuestas de torneo no pasan por aquí: se pagan en fichas (Redis). Ver abajo.

## Apuestas de torneo (HU2-09, HU2-10, Motor → Pagos)

| Endpoint | Entrada | Respuestas |
| --- | --- | --- |
| `POST /internal/bets/torneo` | `{bet_id, user_id, market_id, option, amount, multiplier, lap}` | 201 `{bet_id, event_id, status, payout, nueva}` · 200 reenvío con los mismos datos · 404 mercado inexistente · 409 `mercado_cerrado`, `ya_apostaste` o `datos_distintos` |
| `POST /internal/bets/torneo/{bet_id}/settlement` | `{result: "won"\|"lost"}` | 201 · 200 ya estaba con el mismo resultado · 404 apuesta inexistente · 409 `datos_distintos` (otro resultado) · 422 apuesta individual |

- `lap` no cuenta para la idempotencia (ni aquí ni en el débito): un reintento
  puede llegar en otra vuelta y se conserva la del primer intento.
- Ruta aparte y no un `mode` en `/internal/debit`: el débito y `/settlements`
  mueven tokens y su idempotencia es la clave del ledger. Las fichas viven en
  Redis (HU2-11): aquí solo queda la fila de `bets` (RNF-20), sin tocar
  `wallets` ni `ledger_entries`. La clave de idempotencia es el `bet_id`.
- Errores 409 con `detail = {"codigo", "mensaje"}`.
- Misma regla de mercado `abierto` y de una apuesta por usuario y mercado
  (en cualquier modo, `uq_bets_user_market`) que el débito.
- La liquidación guarda `payout` en fichas (monto × multiplicador truncado; 0
  si perdió). Las fichas se acreditan en Redis desde el Motor.
- `POST /internal/markets/{id}/liquidated` responde 409 mientras quede
  cualquier apuesta `pending`, individual o de torneo.
- `GET /internal/events/{id}/pendientes` → `{event_id, mercados_sin_liquidar,
  apuestas_torneo_pending}` (404 si el evento no existe). Cuenta los mercados
  del evento con `status` distinto de `liquidado` y las apuestas `torneo`
  `pending`. El Motor cierra el torneo (HU2-12) solo con los dos en 0.

## Consultas del administrador por el Broker (HU2-20, HU2-21, HU2-22)

Pagos corre un **consumidor AMQP aparte** (contenedor `pagos-consumer`,
`python -m app.consumer`) que responde las consultas del administrador. No es
una ruta HTTP: llega por RabbitMQ.

| Elemento | Valor |
| --- | --- |
| Cola de consultas | `admin.consultas` (durable), `prefetch = 1` (RF-30) |
| Respuesta | a la cola `reply_to` del mensaje, con el mismo `correlation_id` |
| Consulta | `{"tipo":"rentabilidad","filtros":{event_id?,desde?,hasta?,kind?,template?,top_n?}}` |
| Consulta | `{"tipo":"resumen_financiero","filtros":{event_id?,desde?,hasta?,kind?,modo?}}` |
| Consulta | `{"tipo":"horarios"\|"participacion","filtros":{event_id?,desde?,hasta?,kind?,modo?}}` |
| Respuesta | `{"tipo":…,"ok":true,"datos":{…}}` o `{"ok":false,"error":"…"}` |

Calcula, por `kind` (estatica/dinamica) y `template`: apuestas, % de acierto,
apostado, pagado, ganancia neta, multiplicador promedio y mercados generados, más
el ranking de plantillas con más y menos ganancia. La ganancia se mide sobre las
apuestas **individuales** (tokens); las de torneo mueven fichas y no cuentan.

**Resumen financiero (HU2-20):** tokens comprados (y su equivalente en COP),
apostado y pagado en individual, inscripciones cobradas y devueltas, premios y
ganancia neta, más lo que sigue en juego (botín y apuestas sin resolver). Sale
del ledger. Lógica en `app/services/resumen_financiero.py`; detalle en
`documentation/hu2-20-resumen-financiero.md`.

**Horarios y participación (HU2-22):** ganancia y volumen apostado por franja
horaria (hora de Colombia) y por vuelta; y, por evento, inscritos, jugadores
solo individuales, botín y ganancia de cada modo. Lógica en
`app/services/horarios.py` y `app/services/participacion.py`; detalle en
`documentation/hu2-22-horarios-participacion.md`.

Lo publica Admin (HU2-18). Lógica del consumidor en `app/consumer.py` y
`app/services/consulta_handler.py`. Detalle de la rentabilidad en
`documentation/hu2-21-rentabilidad.md`.

## Escritura de mercados (HU2-07 y HU2-08, Motor → Pagos)

| Endpoint | Entrada | Respuestas |
| --- | --- | --- |
| `POST /internal/markets` | `{market_id, event_id, kind, template, question, options: [{opcion, multiplicador}], status?, opens_at?, closes_at?, race_close_s?}` | 201 creado · 200 reintento con los mismos datos · 404 evento inexistente · 409 mismo `market_id` con otros datos · 422 menos de 2 opciones, nombres repetidos o multiplicador ≤ 0 |
| `POST /internal/markets/{market_id}/open` | — | 200 `MarketOut` (programado → abierto; ya abierto no cambia) · 404 · 409 cerrado o liquidado |
| `POST /internal/markets/{market_id}/close` | — | 200 `MarketOut` (programado/abierto → cerrado; ya cerrado o liquidado no cambia) · 404 |
| `POST /internal/markets/{market_id}/resolve` | `{winning_option}` | 200 `MarketOut` (guarda el ganador; el mismo ganador otra vez no cambia) · 404 · 409 mercado no cerrado u otro ganador ya guardado · 422 opción que no es del mercado |
| `POST /internal/markets/{market_id}/liquidated` | — | 200 `{market_id, status, nueva}` (cerrado con ganador → liquidado; repetirlo no cambia) · 404 · 409 sin ganador, no cerrado o con apuestas `pending` |
| `GET /internal/markets?status=&resuelto=&limit=` | — | 200 lista de `MarketOut` (HU2-10 busca `status=cerrado&resuelto=true`) |
| `GET /internal/markets/{market_id}` | — | 200 `MarketOut` (estado, opciones, multiplicadores; HU2-09) · 404 |
| `GET /internal/markets/{market_id}/bets?mode=&status=&user_id=` | — | 200 apuestas del mercado (HU2-10; `user_id` para HU2-13) · 404 |

- `market_id` lo genera quien llama y hace de clave de idempotencia. Al comparar
  un reintento se ignora `status` (pudo avanzar con open/close).
- Cada transición bloquea la fila con `FOR UPDATE`. `resolve` no cambia el
  `status`: el liquidador (HU2-10) paga y luego llama a `/liquidated`.

## Cierre del evento y reparto del botín (HU2-12, Motor → Pagos)

| Endpoint | Entrada | Respuestas |
| --- | --- | --- |
| `POST /internal/events/{event_id}/close` | `{"players": [{user_id, chips_final, chips_wagered}]}` + `Idempotency-Key: event-close:{event_id}` | 201 `{event_id, status, tournament_status, pot, commission, prizes_total, residue, players[], nueva}` · 200 ya estaba cerrado (devuelve lo guardado, no paga) · 400 clave inválida · 404 evento inexistente o ganador sin billetera · 409 evento sin largar, jugadores que no coinciden con los inscritos o reparto previo con otras fichas |

- El Motor manda las fichas finales de **todos** los inscritos (viven en
  Redis, HU2-11). Pagos calcula y paga en una sola transacción, con la fila
  del evento bloqueada (`FOR UPDATE`).
- Comisión = piso(`pot × commission_pct / 100`). El resto se reparte
  50 / 30 / 20 % entre los 3 primeros puestos **elegibles** (apostaron al menos
  `EVENT_MIN_WAGER_PCT` de las fichas iniciales, redondeado hacia arriba).
- Empates: el grupo ocupa un solo puesto y divide su porcentaje; el siguiente
  grupo toma el puesto que sigue (1,1,2). Cada premio se trunca a tokens
  enteros; truncamientos y puestos sin elegibles son el `residue` (casa).
  Siempre `prizes_total + commission + residue == pot` (RNF-11).
- Escribe en `event_entries` `chips_final`, `chips_wagered`, `position_final`
  (puesto entre todos los inscritos), `eligible` y `prize`; acredita `wallets`
  y anota `prize` en el ledger (`event-prize:{evento}:{usuario}`). Deja
  `status = finalizado` y `tournament_status = repartido`.
- Torneo cancelado en la largada: con `players: []` solo finaliza la carrera.
- Lógica en `app/services/reparto.py` (`calcular_reparto` es una función pura).
  Detalle en `documentation/hu2-12-reparto-botin.md`.

## Correr

Con todo el sistema: `docker compose up --build` desde la raíz. Pagos (puerto
8000) no publica puerto al host: solo lo alcanzan el Orquestador (red
`orq_backend`) y el Motor (red `motor_pagos`), y su base está en `datos_pagos`.
El consumidor (`pagos-consumer`) está en `broker` y `datos_pagos`. Se prueba con
las pruebas o con el flujo completo por el Gateway.

Pruebas (Python 3.12+). El PostgreSQL del compose no publica su puerto, así
que se usa uno aparte:

```bash
docker run -d --name pg-pruebas -e POSTGRES_USER=arqui -e POSTGRES_PASSWORD=arqui_pass \
    -e POSTGRES_DB=pagos_db -p 55432:5432 postgres:17-alpine
cd services/pagos
pip install -r requirements-dev.txt
DATABASE_URL=postgresql+psycopg://arqui:arqui_pass@localhost:55432/pagos_db pytest
```

Sin PostgreSQL accesible, las pruebas que tocan la BD se saltan.

> **`create_all` no modifica tablas existentes.** Si tu volumen tiene tablas de
> una versión anterior del modelo, recréalo con `docker compose down -v`. Para
> traer las cuentas y saldos del prototipo 1, ver `scripts/migrar-p1.sh`.
