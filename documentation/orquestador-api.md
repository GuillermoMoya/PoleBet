# Orquestador — contrato del API (T2-02)

Contrato del Orquestador del prototipo 2: qué rutas recibe del API Gateway, qué responde y a qué servicio llama en cada paso. Lo acuerdan Daniel (T2-02), Michael (HU2-06, HU2-09) y Misael (HU2-01, HU2-03). Los nombres de tablas, estados y reglas salen del documento «PoleBet — Prototipo 2»; los valores entre corchetes son los tentativos de ese documento.

## 1. Qué es y qué no hace

El Orquestador (Go, puerto interno 8081) coordina los flujos que tocan varios servicios: registro, página del usuario (SSR), compra de tokens, calendario, inscripción, apuesta y consulta de la apuesta propia. Además reenvía al Front dos fotos iniciales que lee del Motor (§3.8). Llama a Usuarios, Pagos y Motor en orden, responde un solo resultado y, si falla un paso intermedio, reintenta lo idempotente para no dejar el flujo a medias.

No hace:

- **No valida la cookie de sesión.** Eso lo hace el Gateway con `auth_request` contra Usuarios. El Orquestador solo verifica la firma de la identidad que Usuarios emite y el Gateway reenvía (`X-User-Token`, §2).
- **No tiene base de datos** ni lee las de otros servicios (RNF-18). Todo dato lo pide por REST.
- **No lo llama ningún otro servicio.** Solo recibe tráfico del Gateway; Usuarios, Pagos y Motor nunca lo llaman.
- **No aplica reglas de dinero ni de apuestas.** Saldo, tope [500], mercado abierto, fichas e idempotencia del débito los decide quien es dueño del dato (Pagos o Motor). El Orquestador solo valida la forma del cuerpo y el rol.

## 2. Entrada

### Rutas y prefijo

Las rutas públicas llevan el prefijo `/api`, que pone el Gateway. En este documento se escriben con el prefijo (`/api/eventos`); el Gateway le pasa al Orquestador la ruta sin él (`/eventos`).

La única ruta del Orquestador que el Gateway deja pasar sin `auth_request` es `POST /api/registro` (`GET /health` no exige identidad, pero por el Gateway `/api/health` sí pasa por `auth_request`; el healthcheck de Compose la llama directo). Tampoco pasan por `auth_request` `/api/auth/*` (Usuarios) ni `/api/admin/` (Admin), que no llegan al Orquestador. Todas las demás rutas del Orquestador exigen sesión de jugador.

### Identidad del jugador (header del Gateway)

| Header | Valor | Si falta o es inválido |
| --- | --- | --- |
| `X-User-Token` | JWT EdDSA (Ed25519) firmado por Usuarios: `sub` (uuid de `users.id`), `rol`, `iss` = `usuarios`, `aud` = `polebet`, `iat`, `exp` (60 s) | 401 `sin_sesion` |

- **Escenario 4 (T3-05):** el Orquestador verifica la firma con la llave pública de Usuarios (`IDENTIDAD_LLAVE_PUBLICA`). Antes leía `X-User-Id` y `X-User-Rol` en texto, y cualquier contenedor que llegara al Orquestador podía escribirlos con el id de otro jugador; ahora esas cabeceras se ignoran.
- **Decisión: los valores del `rol` son `player` y `admin`**, los mismos de `users.role`. «Rol jugador» en el documento del P2 es solo texto.
- Todas las rutas con sesión son de jugador: si el `rol` no es `player`, responde 403 `solo_jugadores`. El administrador usa la CLI, no la web. El rol se valida aquí y no en Pagos.
- **Gateway:** copia `X-User-Token` de la respuesta de `auth_request` y borra el que mande el cliente (y `X-User-Id`, `X-User-Rol`) en todas las rutas. Ver `documentation/prototipo3/escenario-4-auth-servicios/README.md`.

### Formato de error común

Todas las respuestas de error tienen el mismo cuerpo:

```json
{ "error": "Mercado cerrado", "codigo": "mercado_cerrado" }
```

- `error`: mensaje en español que el front puede mostrar tal cual. Es compatible con `services/front/src/api/http.ts`, que ya lee `error`.
- `codigo`: identificador estable en `snake_case` para que el front decida qué hacer sin comparar textos.

| HTTP | `codigo` | Cuándo |
| --- | --- | --- |
| 400 | `cuerpo_invalido` | JSON mal formado, campo faltante, de otro tipo o desconocido |
| 400 | `falta_idempotency_key` | Ruta que exige `Idempotency-Key` y no llegó (o pasa de 128 caracteres) |
| 401 | `sin_sesion` | Falta `X-User-Token` o no verifica (firma, vencimiento, emisor, audiencia, id o rol) |
| 403 | `solo_jugadores` | El `rol` de la identidad firmada es distinto de `player` |
| 404 | `evento_no_existe` | El evento no existe |
| 404 | `mercado_no_existe` | El mercado no existe |
| 404 | `sin_apuesta` | El jugador no apostó en ese mercado (§3.7) |
| 409 | `correo_registrado` | «Este correo ya está registrado» |
| 409 | `inscripciones_cerradas` | La carrera ya largó |
| 409 | `mercado_cerrado` | «Mercado cerrado» (RF-13) |
| 409 | `ya_apostaste` | Ya hay una apuesta del jugador en ese mercado (único `user_id`, `market_id`) |
| 409 | `clave_reutilizada` | La `Idempotency-Key` ya se usó con otro contenido |
| 422 | `saldo_insuficiente` | No alcanza el saldo en tokens |
| 422 | `fichas_insuficientes` | No alcanzan las fichas del torneo (incluye llegar a 0) |
| 422 | `monto_invalido` | Monto ≤ 0, o supera el máximo individual de [500] tokens, o monto de compra inválido |
| 422 | `opcion_invalida` | La opción no pertenece al mercado |
| 503 | `servicio_no_disponible` | Un servicio no respondió tras los reintentos |
| 500 | `error_interno` | Cualquier otro caso (se registra en el log) |

### Nombres de la API pública

En español y iguales en todos los flujos:

| Campo | Significado |
| --- | --- |
| `usuario` | `{id, nombre, email, rol}` (mismo objeto que el P1) |
| `saldo` | tokens en `wallets.balance` |
| `evento_id`, `mercado_id`, `apuesta_id` | ids de `events`, `markets` y `bets` |
| `largada` | `events.starts_at` (ISO 8601) |
| `estado` | `events.status`: `programado` \| `en_curso` \| `finalizado` |
| `estado_torneo` | `events.tournament_status`: `abierto` \| `activo` \| `cancelado` \| `repartido` |
| `carrera` | `events.race_key`: carrera descargada en MongoDB (ej. `2024_monza`); no es el `evento_id` |
| `inscritos`, `botin` | cantidad de filas del evento en `event_entries` (incluye las devueltas si el torneo se canceló) y `events.pot` |
| `devuelta` | la inscripción se devolvió: inscrito y `tournament_status = cancelado` |
| `costo_inscripcion`, `fichas_iniciales` | `events.buy_in` e `events.initial_chips` |
| `opcion`, `monto`, `multiplicador` | `bets.option`, `bets.amount`, `bets.multiplier` |
| `modo` | `bets.mode`: `individual` \| `torneo` |
| `fichas`, `puesto` | fichas actuales y puesto en el ranking del torneo |

## 3. Flujos

### 3.1 Registro (RF-01, HU2-01)

`POST /api/registro` — **sin sesión**.

```json
// Petición
{ "nombre": "Ana", "email": "ana@correo.co", "contrasena": "clave-segura" }

// 201
{ "usuario": { "id": "0b6c…", "nombre": "Ana", "email": "ana@correo.co", "rol": "player" } }
```

Errores: 400 `cuerpo_invalido` (también los errores de validación de Usuarios: correo mal formado, contraseña corta), 409 `correo_registrado`, 503 `servicio_no_disponible`.

No abre sesión: después del registro el front hace login (Gateway → Usuarios), igual que en el P1.

**Pasos**

| # | Llama a | Ruta | Espera |
| --- | --- | --- | --- |
| 0 | — | — | El Orquestador genera el `user_id` (uuid v4) |
| 1 | Pagos | `POST /internal/wallets {user_id}` · `Idempotency-Key: wallet:{user_id}` | 201 creada o 200 ya existía; saldo 0 |
| 2 | Usuarios | `POST /internal/users {id, nombre, email, contrasena}` · `Idempotency-Key: user:{user_id}` | 201 con el usuario (rol `player`); 200 si el `id` ya existía con el mismo correo; 409 si el correo existe; 422 datos inválidos (→ `cuerpo_invalido`) |

**Decisión: la billetera va primero.** Así nunca queda una cuenta sin billetera (RF-01): la cuenta solo existe si la billetera ya existe.

**Si falla**

- Paso 1: es idempotente; se reintenta con la misma clave. Si sigue fallando → 503 y no se crea nada en Usuarios.
- Paso 2: se reintenta con el mismo `id` (Usuarios debe responder 200 si el `id` ya existe con el mismo correo, ver §5). Si el correo está repetido → 409 `correo_registrado`; si sigue fallando → 503.
- **Sin compensación.** Si el paso 2 no termina, queda una billetera con saldo 0 de un `user_id` que nadie usa. Es inofensiva: nadie puede iniciar sesión con ese id ni acreditarle tokens.
- Esas billeteras no afectan el resumen financiero: HU2-20 sale del ledger y ellas nunca tienen movimientos.

### 3.2 Página del usuario SSR (RF-04, HU2-03)

`GET /api/pagina-usuario` — sesión de jugador. La llama el servidor SSR del Front reenviando la cookie del jugador; el Gateway la valida y agrega los headers.

```json
// 200
{
  "usuario": { "id": "0b6c…", "nombre": "Ana", "email": "ana@correo.co", "rol": "player" },
  "saldo": 1250,
  "eventos": [
    { "evento_id": "7c2a…", "carrera": "2024_monza", "estado": "en_curso",
      "estado_torneo": "activo", "largada": "2026-10-26T16:00:00Z", "devuelta": false,
      "fichas": 1340, "puesto": 2, "premio": null }
  ],
  "apuestas_activas": [
    { "apuesta_id": "7f1e…", "mercado_id": "…", "evento_id": "7c2a…",
      "opcion": "VER", "monto": 200, "modo": "individual", "multiplicador": 2.5 }
  ],
  "transacciones": [
    { "tipo": "purchase", "tokens": 50, "evento_id": null, "creada_en": "2026-10-26T15:02:11Z" }
  ],
  "avisos": []
}
```

`transacciones` son las últimas 10 de `ledger_entries`; `tipo` es `ledger_entries.type` (`purchase`, `debit`, `settle`, `buy_in`, `refund`, `prize`). Respuesta con `Cache-Control: no-store`.

**Pasos** (todos en paralelo salvo el 6, que depende del 3)

| # | Llama a | Ruta | Para |
| --- | --- | --- | --- |
| 1 | Usuarios | `GET /internal/users/{user_id}` | `usuario` |
| 2 | Pagos | `GET /internal/wallets/{user_id}` | `saldo` |
| 3 | Pagos | `GET /internal/users/{user_id}/event-entries` | eventos donde está inscrito, con `status`, `tournament_status`, `chips_final`, `position_final`, `prize` |
| 4 | Pagos | `GET /internal/users/{user_id}/bets?status=pending` | `apuestas_activas` |
| 5 | Pagos | `GET /internal/users/{user_id}/ledger?limit=10` | `transacciones` |
| 6 | Motor | `GET /internal/torneos/{evento_id}/jugadores/{user_id}` | `fichas` y `puesto` en vivo (Redis), solo para eventos con `tournament_status = activo` |

Fichas y puesto: si el torneo está `activo` salen del Motor (Redis); si está `repartido` salen de `event_entries` (`chips_final`, `position_final`); si está `abierto` o `cancelado` van en `null`.

Torneo cancelado (RF-08): la fila de `event_entries` se queda como historial y el evento sigue en la lista con `devuelta: true`. El estado sale de `events.tournament_status = cancelado`, y la devolución se ve en `transacciones` como un movimiento `refund`.

**Si falla** (solo hay lecturas, así que todas se reintentan)

- Usuarios no responde → 503: sin perfil no hay página. Si Usuarios responde 404 (la cuenta ya no existe) → 401 `sin_sesion`.
- Una lectura de Pagos falla → 200 con `usuario`, esa sección en `null` y su mensaje en `avisos` (por ejemplo «No pudimos cargar tu saldo»). Cada sección falla por separado. La página no se rompe (HU2-03).
- Motor no responde → 200 con `fichas` y `puesto` en `null` en esos eventos y un aviso.

### 3.3 Compra de tokens (RF-05, HU2-04)

`GET /api/billetera` — sesión de jugador.

```json
// 200
{ "saldo": 1250, "cop_por_token": 1000 }
```

Pasos: Pagos `GET /internal/wallets/{user_id}` (trae `balance` y la tasa configurada). Lectura: se reintenta; si Pagos no responde → 503.

`POST /api/billetera/compras` — sesión de jugador, **`Idempotency-Key` obligatoria** (la genera el front una vez por compra y la reutiliza en los reintentos, RNF-12).

```json
// Petición
{ "monto_cop": 50000 }

// 201 compra nueva · 200 reenvío de una compra ya hecha (no acredita de nuevo)
{ "compra_id": 41, "tokens_acreditados": 50, "saldo": 1300, "creada_en": "2026-10-26T15:02:11Z" }
```

1 token (PoleCoin) = 1000 COP: con `cop_por_token` 1000, una compra de 50 000 COP acredita 50 tokens.

Errores: 400 `falta_idempotency_key`, 400 `cuerpo_invalido` (falta `monto_cop` o no es entero), 409 `clave_reutilizada`, 422 `monto_invalido`, 503.

Las reglas del monto (mayor que 0, conversión con la tasa, topes) no las decide el Orquestador: las aplica Pagos (HU2-04, Juan Diego) y el Orquestador solo traduce su 422 a `monto_invalido`.

**Pasos**

| # | Llama a | Ruta | Espera |
| --- | --- | --- | --- |
| 1 | Pagos | `POST /internal/purchases {user_id, monto_cop}` · `Idempotency-Key: purchase:{user_id}:{clave del front}` | 201 o 200 con el movimiento del ledger (`type = purchase`) y el saldo nuevo |

La clave lleva el `user_id` para que dos jugadores que generen la misma clave no choquen. Error de red, timeout, 502, 503 o 504 → reintento con la misma clave. 409 y 422 de Pagos → se traducen y se responden sin reintentar; otro código de Pagos → 500 `error_interno`.

### 3.4 Calendario de eventos (RF-06, HU2-05)

`GET /api/eventos` — sesión de jugador. Eventos con `status` `programado` o `en_curso`.

```json
// 200
{
  "eventos": [
    { "evento_id": "7c2a…", "carrera": "2024_monza", "estado": "programado",
      "estado_torneo": "abierto", "largada": "2026-10-26T16:00:00Z", "inscritos": 3, "botin": 300,
      "costo_inscripcion": 100, "fichas_iniciales": 1000 }
  ]
}
```

`GET /api/eventos/{evento_id}` — lo mismo de un evento, más sus mercados estáticos y si el jugador está inscrito.

```json
// 200
{
  "evento": { "evento_id": "7c2a…", "carrera": "2024_monza", "estado": "programado",
              "estado_torneo": "abierto", "largada": "2026-10-26T16:00:00Z", "inscritos": 3, "botin": 300,
              "costo_inscripcion": 100, "fichas_iniciales": 1000 },
  "mercados_estaticos": [
    { "mercado_id": "…", "plantilla": "ganador", "pregunta": "¿Quién gana la carrera?",
      "estado": "abierto", "cierra_en": "2026-10-26T16:00:00Z",
      "opciones": [ { "opcion": "VER", "multiplicador": 2.5 } ] }
  ],
  "mi_inscripcion": { "inscrito": true, "devuelta": false }
}
```

`evento_id` es un uuid (`events.id`): si no tiene esa forma, responde 404 `evento_no_existe` sin llamar a Pagos. Ambas respuestas llevan `Cache-Control: no-store`.

`mi_inscripcion.devuelta` es `true` cuando el jugador está inscrito y `tournament_status = cancelado` (RF-08): la fila de `event_entries` se queda como historial y la devolución está en el ledger como `refund`. `inscritos` cuenta todas las filas del evento en `event_entries`.

Errores: 404 `evento_no_existe`, 503.

**Pasos**

| Ruta pública | Llama a | Ruta interna |
| --- | --- | --- |
| `GET /api/eventos` | Pagos | `GET /internal/events?status=programado,en_curso` |
| `GET /api/eventos/{id}` | Pagos | `GET /internal/events/{id}` |
| | Pagos | `GET /internal/events/{id}/markets?kind=estatica` |
| | Pagos | `GET /internal/events/{id}/registrations/{user_id}` (404 = no inscrito) |

Las tres del detalle van en paralelo. Son lecturas: se reintentan; si Pagos no responde al evento o a los mercados → 503. Si falla solo la consulta de la inscripción, se responde igual con `mi_inscripcion` en `false`/`false`.

**Decisión: no hay ruta de «vista previa» de la apuesta (RF-09).** Para mostrar el modo antes de confirmar, el front usa `mi_inscripcion` y `estado_torneo` de esta ruta, y el multiplicador del mercado que llega por WebSocket. Las estáticas siempre son individuales; en las dinámicas, inscrito con torneo `activo` = torneo, y si no, individual.

### 3.5 Inscripción al torneo (RF-07, HU2-06)

`POST /api/eventos/{evento_id}/inscripcion` — sesión de jugador, sin cuerpo. No necesita `Idempotency-Key` del front: la clave la arma el Orquestador y es la misma en cada intento.

```json
// 201 inscrito ahora · 200 ya estaba inscrito (no se cobra)
{ "evento_id": "7c2a…", "ya_inscrito": false, "costo_inscripcion": 100,
  "fichas_iniciales": 1000, "botin": 400, "saldo": 1150 }
```

`saldo` son los tokens que le quedan al jugador, también cuando ya estaba inscrito.

Errores: 404 `evento_no_existe` (también si `evento_id` no es un uuid), 409 `inscripciones_cerradas`, 422 `saldo_insuficiente`, 503.

**Pasos**

| # | Llama a | Ruta | Espera |
| --- | --- | --- | --- |
| 1 | Pagos | `POST /internal/events/{evento_id}/registrations {user_id}` · `Idempotency-Key: event-entry:{evento_id}:{user_id}` | 201 inscrito (débito `buy_in` en el ledger, suma al `pot` y crea la fila en `event_entries`, todo en una transacción); 200 ya inscrito |

**Decisiones**

- **Un solo paso, sin llamada al Motor y sin compensación.** Las fichas en Redis se crean en la largada, con los `players` que devuelve `POST /internal/events/{id}/start`. Antes de la largada, el ranking muestra inscritos y botín desde Pagos.
- **Ya inscrito → 200 con `ya_inscrito: true` y sin cobro.** Con la clave determinista, un reintento y un segundo intento son lo mismo; no se cobra dos veces (RNF-12).
- Error de red, timeout, 502, 503 o 504 → reintento con la misma clave.

> **Nota:** RF-07 se ajusta: el inscrito entra al ranking en la largada (avisar a Guillermo).

### 3.6 Apuesta (RF-12, HU2-09)

`POST /api/apuestas` — sesión de jugador, **`Idempotency-Key` obligatoria** (una por apuesta, reutilizada en los reintentos; HU2-09 corrige el front que generaba una por clic).

```json
// Petición
{ "mercado_id": "…", "opcion": "si", "monto": 200 }

// 201 apuesta nueva · 200 reenvío con la misma clave (no se debita de nuevo)
{ "apuesta_id": "7f1e…", "mercado_id": "…", "opcion": "si", "monto": 200,
  "modo": "torneo", "multiplicador": 1.8, "pago_si_acierta": 360,
  "saldo": null, "fichas": 1140 }
```

En modo `individual` viene `saldo` (tokens que quedan) y `fichas` en `null`; en `torneo`, al revés. `pago_si_acierta` = monto × multiplicador, en tokens o fichas según el modo.

Errores: 400 `cuerpo_invalido` / `falta_idempotency_key`, 404 `mercado_no_existe`, 409 `mercado_cerrado` / `ya_apostaste` / `clave_reutilizada`, 422 `monto_invalido` / `opcion_invalida` / `saldo_insuficiente` / `fichas_insuficientes`, 503.

**Pasos**

| # | Llama a | Ruta | Espera |
| --- | --- | --- | --- |
| 1 | — | — | Valida identidad, rol, `Idempotency-Key` (1 a 128 caracteres) y forma del cuerpo: `mercado_id` y `opcion` no vacíos, sin campos desconocidos (si no, `cuerpo_invalido`); `monto` entero > 0 (si no, `monto_invalido`) |
| 2 | Motor | `POST /internal/apuestas {user_id, mercado_id, opcion, monto}` · reenvía la `Idempotency-Key` del front | 201 o 200 con la apuesta, el modo y el saldo o las fichas |

**Decisión: el modo lo decide el Motor.** El Motor sabe si el jugador es inscrito activo porque tiene sus fichas en Redis (se crean en la largada; si el torneo se canceló no existen). El Orquestador no consulta a Pagos en este flujo.

Lo que hace el Motor (HU2-09, Michael): valida mercado abierto en tiempo de carrera (RF-13, RNF-19), opción, modo, tope de [500] tokens en individual y fichas suficientes en torneo; en individual pide a Pagos debitar y registrar en una sola transacción; en torneo escribe el delta en Redis y Pagos registra la apuesta. Deriva el `bet_id` del par (usuario, clave) (`idDeterminista` en `services/motor/internal/apostar/apostar.go`), así que la misma clave da la misma apuesta. Si un paso interno del Motor falla, lo deshace el Motor.

**Si falla:** error de red, timeout, 502, 503 o 504 del Motor → el Orquestador reintenta con la misma clave. Cualquier otra respuesta de error se traduce por su `codigo` a la tabla común sin reintentar; si el Motor responde `servicio_no_disponible` (no alcanzó a Pagos) → 503, y un `codigo` desconocido → 500 `error_interno`.

### 3.7 Mi apuesta en un mercado (RF-17, HU2-13)

`GET /api/mercados/{mercado_id}/mi-apuesta` — sesión de jugador. La usa el panel de dinámicas al montarse (p. ej. tras recargar la página) para volver a mostrar lo que apostó el jugador y, si ya se liquidó, el resultado. También la repite si el mercado se resolvió y no llegó `resultado_apuesta` por WebSocket.

```json
// 200
{ "apuesta_id": "7f1e…", "mercado_id": "…", "opcion": "si", "monto": 200,
  "modo": "torneo", "multiplicador": 1.8, "status": "won", "payout": 360 }
```

`status` y `payout` son los de `bets` tal cual: `pending` \| `won` \| `lost`; `payout` es `null` mientras está `pending`, 0 si perdió, y está en tokens o fichas según el `modo`. Respuesta con `Cache-Control: no-store`.

Errores: 404 `sin_apuesta` (no apostó), 404 `mercado_no_existe` (no existe o el id no es un uuid), 503.

**Pasos**

| # | Llama a | Ruta | Espera |
| --- | --- | --- | --- |
| 1 | — | — | Valida identidad y rol |
| 2 | Pagos | `GET /internal/markets/{mercado_id}/bets?user_id={user_id}` | 200 con a lo sumo una apuesta (único `user_id`, `market_id`); lista vacía → `sin_apuesta`; 404 o 422 → `mercado_no_existe` |

No trae saldo, fichas ni puesto: el saldo lo da `GET /api/billetera` y las fichas y el puesto el ranking del torneo por WebSocket.

### 3.8 Fotos iniciales de la carrera (posiciones y apuesta dinámica)

El Front las pide al cargar o recargar `/carrera`, para pintar sin esperar al WebSocket. Las dos son de jugador, reenvían el cuerpo del Motor tal cual (el Orquestador no lo interpreta) y responden con `Cache-Control: no-store`.

| Ruta pública | Llama a | Ruta interna | Respuesta |
| --- | --- | --- | --- |
| `GET /api/posiciones` | Motor | `GET /internal/posiciones` | 200 con la última foto de posiciones · 404 `{"error": …}` del Motor si no hay carrera en curso |
| `GET /api/dinamica-actual` | Motor | `GET /internal/dinamica-actual` | 200 con el mercado dinámico vigente (el mismo payload que el mensaje `mercado_dinamico` del WebSocket) · 404 `{"error": …}` del Motor si no hay uno |

El 404 se reenvía con el cuerpo del Motor, que no tiene `codigo`. Cualquier otro estado del Motor, o que no responda tras los reintentos → 503 `servicio_no_disponible`. La forma de cada foto está en `services/motor/README.md`.

## 4. Llamadas salientes

### Configuración

Variables de entorno. Todas son obligatorias y sin valor por defecto (el servicio no arranca si falta una), salvo `HTTP_PORT`, que es opcional como en el motor.

| Variable | Uso |
| --- | --- |
| `HTTP_PORT` | Puerto de escucha; opcional, por defecto 8081 |
| `USUARIOS_BASE_URL` | `http://usuarios:8001` en Compose |
| `PAGOS_BASE_URL` | `http://pagos:8000` |
| `MOTOR_BASE_URL` | `http://motor:8080` |
| `TOKEN_HACIA_USUARIOS`, `TOKEN_HACIA_PAGOS`, `TOKEN_HACIA_MOTOR` | Token de servicio de cada destino, mínimo 32 caracteres y distintos entre sí (escenario 4: cada servicio acepta solo el suyo) |
| `IDENTIDAD_LLAVE_PUBLICA` | Ruta de la llave pública de Usuarios para verificar `X-User-Token` |

### Headers en cada llamada

| Header | Valor |
| --- | --- |
| `X-Internal-Service-Token` | El token de ese destino (`TOKEN_HACIA_USUARIOS`, `TOKEN_HACIA_PAGOS` o `TOKEN_HACIA_MOTOR`) |
| `Idempotency-Key` | La del flujo (tabla de abajo), cuando el destino la pide |
| `X-Request-Id` | Id del flujo para seguirlo en los logs: el que trae la petición si es válido (1 a 128 caracteres ASCII visibles), si no uno nuevo. Hoy el Gateway no lo agrega, así que casi siempre lo genera el Orquestador. También vuelve en la respuesta |
| `Content-Type` | `application/json`, solo si la llamada lleva cuerpo |

### Claves de idempotencia

| Flujo | Clave hacia el destino |
| --- | --- |
| Registro (billetera) | `wallet:{user_id}` |
| Registro (cuenta) | `user:{user_id}` (Usuarios la acepta opcional; el id ya hace idempotente la creación) |
| Compra | `purchase:{user_id}:{clave del front}` |
| Inscripción | `event-entry:{evento_id}:{user_id}` (la que ya valida el PR #21) |
| Apuesta | la clave del front, tal cual; el Motor la combina con el `user_id` |

### Timeouts y reintentos (`internal/interno`)

- Timeout de 3 s por llamada.
- Hasta 3 intentos, con esperas de 200 ms y 400 ms entre ellos.
- Solo se reintenta ante error de red, timeout, 502, 503 o 504, y solo en llamadas idempotentes: GET y POST con `Idempotency-Key`. Nunca se reintenta un 4xx.
- Un 500 tampoco se reintenta.
- Si se agotan los intentos → 503 `servicio_no_disponible` (o un aviso, en la página SSR).

### Circuit breaker (`internal/circuito`, escenario C4 del P4)

- Un circuito por destino (Usuarios, Pagos y Motor), como transporte HTTP de cada `interno.Cliente`. Cada intento cuenta por separado.
- Cuentan como fallo los mismos casos que se reintentan: error de red, timeout, 502, 503 y 504. Un 4xx o un 500 no cuentan, y una petición que el jugador cancela tampoco.
- Con 5 fallos seguidos el circuito se abre: durante 30 s las llamadas a ese destino responden 503 `servicio_no_disponible` al instante, **sin reintentar**. Después deja pasar una llamada de prueba (semiabierto): si responde, el circuito se cierra; si falla, vuelve a abrirse otros 30 s.
- Cada cambio de estado queda en el log: `circuito hacia pagos:8000: cerrado -> abierto`.
- Header `X-Dependencia-Caida`: un servicio lo pone en un 5xx cuando el caído es otro servicio del que depende. El circuito no cuenta esas respuestas, porque el destino sí respondió. El Motor lo usa en `POST /internal/apuestas` cuando no alcanza a Pagos (`pagos`) y en `/internal/torneos/...` cuando falla Redis (`redis`). Sin el header, Pagos caído abriría también el circuito hacia el Motor y cortaría las fotos de §3.8.
- El Motor tiene un solo circuito, compartido por todos sus clientes hacia Pagos (`services/motor/internal/circuito`).

### Traducción de errores

Cada flujo traduce las respuestas del servicio que llama a la tabla de errores de §2: con Usuarios y Pagos, por el código HTTP (responden `{detail}`, FastAPI); con el Motor en `POST /internal/apuestas`, por el campo `codigo` de su cuerpo `{error, codigo}`. Un código que el flujo no espera → 500 `error_interno` (el detalle solo va al log). El Orquestador no reenvía esos cuerpos al front; la excepción son los 404 de §3.8.

## 5. Rutas internas que faltan

Ninguna: todas las rutas que llama el Orquestador existen en su destino. La última
en llegar fue `GET /internal/torneos/{evento_id}/jugadores/{user_id}` del Motor →
`{fichas, puesto, fichas_apostadas}` (404 si el jugador no está en el torneo de
Redis, 503 sin Redis). Si falla, la página SSR saca `fichas` y `puesto` en `null`
con el aviso «No pudimos cargar tus fichas en vivo.».

## 6. Preguntas abiertas

Sin preguntas abiertas por ahora.
