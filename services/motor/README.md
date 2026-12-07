# Motor de apuestas (Go)

Lee de MongoDB la carrera que reproduce el Ingestor (HU2-16/19), maneja los mercados y las apuestas, y empuja todo lo que pasa en vivo al front por WebSocket. Para mover tokens le pide a Pagos por REST; las fichas del torneo las guarda en Redis, del que es el único dueño. La ingesta y la reproducción de OpenF1 ya no están en el Motor: el Ingestor es el único que escribe la carrera en Mongo (`carreras`, `eventos_carrera`, `simulaciones`, `reproducciones`). Lo único que el Motor todavía escribe en Mongo es el flujo heredado del P1 (`mercados` y `apuestas_contexto`, ver más abajo).

El Motor escucha en el puerto 8080 solo dentro de la red de Docker: no publica puertos al host. Lo alcanzan el Gateway (`/api/ws` → `GET /ws`) y el Orquestador (rutas `/internal/*`).

## Estructura

```
main.go              # solo arma las piezas y arranca el servidor
internal/config      # variables de entorno (las obligatorias no tienen valor por defecto)
internal/mongodb     # conexión a MongoDB
internal/httpx       # JSON y CORS compartidos
internal/health      # GET /health (503 si MongoDB no responde)
internal/auth        # verifica la identidad firmada por Usuarios (X-User-Token, EdDSA); middleware REST y WebSocket
internal/ws          # hub de WebSocket: GET /ws, Difundir y EnviarA
internal/carrera     # HU2-14: lee de Mongo la simulación del Ingestor y alimenta el tablero de posiciones
internal/posiciones  # HU-05: tablero de posiciones, GET /posiciones, GET /internal/posiciones y difusión de la foto
internal/visor       # HU2-15: trazado de la pista y coordenadas x/y para el visor de pista
internal/estaticas   # HU2-07: Gestor de mercados estáticos (evento, mercado "ganador", largada y resolución en Pagos)
internal/dinamicas   # HU2-08: Gestor de mercados dinámicos (dominio puro + lector de Mongo, cliente de Pagos y worker) y GET /internal/dinamica-actual
internal/apostar     # HU2-09: POST /internal/apuestas (la llama el Orquestador), modo individual o torneo
internal/liquidar    # HU2-10: worker que liquida los mercados de Pagos (individuales en tokens, torneo en fichas)
internal/fichas      # HU2-11: fichas y ranking del torneo en Redis, difusión de ranking_torneo y cierre del torneo (HU2-12)
internal/cierre      # HU2-12: worker que cierra el torneo cuando la carrera terminó y no queda nada pendiente
internal/mercados    # HU-11 (P1 heredado): POST /mercados, GET /mercados/actual y ciclo abierto → cerrado
internal/apuestas    # HU-06 (P1 heredado): POST /apuestas
internal/liquidacion # HU-07 (P1 heredado): liquida los mercados de Mongo; también tiene la rama de torneo de HU2-11
```

**Flujo heredado del P1.** `mercados`, `apuestas` y `liquidacion` (el mercado manual Sí/No del admin) siguen registrados en `main.go`. Están pendientes de decisión: ver [`../../documentation/limpieza-prototipo-1.md`](../../documentation/limpieza-prototipo-1.md). El Gateway solo enruta `/api/ws` al Motor y el resto de `/api/` va al Orquestador, que no expone `/mercados` ni reenvía `POST /apuestas` a esta ruta (su `POST /apuestas` llama a `POST /internal/apuestas`). Por eso, en el stack de Docker Compose, `POST /mercados`, `GET /mercados/actual` y `POST /apuestas` del Motor no tienen camino desde el navegador.

Para agregar una HU, crea un paquete en `internal/` con una función `Register(mux, ...)` y llámala desde `main.go`. Así nadie edita el paquete de otro:

```go
func Register(mux *http.ServeMux, db *mongo.Database, hub *ws.Hub, a *auth.Autenticador) {
	mux.Handle("POST /mercados", a.ExigirRol(auth.RolAdmin, http.HandlerFunc(abrir)))
}
```

## Autenticación (RNF-06)

Escenario 4 (T3-05): el Gateway valida la cookie con Usuarios y le reenvía al motor la **identidad firmada** que devuelve Usuarios (`X-User-Token`). El motor **no le pregunta a Usuarios**: verifica la firma por su cuenta con la llave **pública** de Usuarios. Ya no tiene `JWT_SECRET` ni lee `X-User-Id` ni la cookie: con la pública solo se verifica, así que un motor comprometido no puede fabricar identidades.

Contrato (en `internal/auth/contrato.go`; el emisor es `services/usuarios/app/core/identidad.py`):

| Qué | Valor |
| --- | --- |
| Algoritmo | `EdDSA` / Ed25519 (cualquier otro, incluidos `none` y `HS256`, se rechaza) |
| Header | `X-User-Token` |
| Claim del usuario | `sub`: UUID como string |
| Claim del rol | `rol`: `player` o `admin` |
| Emisor y audiencia | `iss` = `usuarios`, `aud` = `polebet` |
| Vencimiento | `exp` obligatorio (60 s, `IDENTIDAD_TTL_SEGUNDOS` en Usuarios) |

Cómo proteger una ruta:

```go
mux.Handle("POST /apuestas", a.ExigirSesion(http.HandlerFunc(apostar)))                // 401 sin sesión
mux.Handle("POST /mercados", a.ExigirRol(auth.RolAdmin, http.HandlerFunc(abrirMercado))) // 403 si no es admin
```

Dentro del handler, `sesion, _ := auth.SesionDe(r.Context())` entrega `sesion.UserID` y `sesion.Rol`.

**Entre servicios.** Las rutas `/internal/*` del Motor (`POST /internal/apuestas`, `GET /internal/posiciones`, `GET /internal/dinamica-actual`) no usan la identidad del jugador: exigen el header `X-Internal-Service-Token` igual a `TOKEN_DESDE_ORQUESTADOR` (si no, 401). El Motor llama a Pagos con `TOKEN_HACIA_PAGOS` en ese mismo header. Son tokens por pareja de servicios y deben ser distintos: si fueran iguales, el motor no arranca.

## Variables de entorno

| Variable | Obligatoria | Ejemplo |
| --- | --- | --- |
| `MONGO_URI` | sí | `mongodb://arqui:arqui_pass@mongo:27017/apuestas_db?authSource=admin` |
| `MONGO_DB` | sí | `apuestas_db` |
| `IDENTIDAD_LLAVE_PUBLICA` | sí | `/etc/polebet/identidad.pub` (llave pública de Usuarios) |
| `PAGOS_BASE_URL` | sí | `http://pagos:8000` |
| `TOKEN_DESDE_ORQUESTADOR` | sí | Único token que aceptan las rutas `/internal/*` del Motor (lo manda el Orquestador); mín. 32 caracteres |
| `TOKEN_HACIA_PAGOS` | sí | Token con el que el Motor llama a Pagos; distinto del anterior |
| `ALLOWED_ORIGINS` | sí | `http://localhost,http://127.0.0.1` |
| `HTTP_PORT` | no (8080) | `8080` |
| `BETTING_WINDOW_SECONDS` | no (30) | `30` |
| `OBSERVATION_WINDOW_SECONDS` | no (60) | `60` |
| `REDIS_URL` | no (torneo off) | `redis://redis:6379/0` |
| `EVENT_INITIAL_CHIPS` | no (1000) | `1000` |
| `EVENT_COMMISSION_PCT` | no (10) | `10` (se valida al arrancar, pero hoy ningún paquete lo usa: la comisión la calcula Pagos) |
| `EVENT_MIN_WAGER_PCT` | no (50) | `50` |
| `MAX_APUESTA_INDIVIDUAL` | no (500) | `500` (tope en tokens de una apuesta individual, HU2-09) |

Si falta una obligatoria, el motor no arranca y el log dice cuál falta. Sin
`REDIS_URL` el motor arranca igual, pero las apuestas de torneo no se liquidan
en fichas (quedan reintentables): el torneo (HU2-11) necesita Redis.

## Liquidación HU-07 (P1 heredado)

Hay un solo tipo de mercado, Sí/No: **«¿Habrá algún cambio de posición durante
la ventana de observación?»** (`tipo: "cambio_posicion"`). El worker
(`internal/liquidacion`) consulta cada 2 s los mercados ya `cerrado` cuyo
`observa_hasta` pasó (el cierre es de HU-11) y decide:

- **Sí** si la reproducción de la carrera (la simulación que corre el Ingestor)
  emitió algún evento de posición con `emitido_en` en `[cierra_en, observa_hasta]`.
- **No** si no emitió ninguno y la reproducción estuvo viva toda la ventana
  (latido en la colección `reproducciones`).
- Si no hay eventos ni latido, el mercado queda `cerrado`, registra
  `liquidacion_error` en MongoDB y reintenta. Lo mismo ante una falla de Pagos
  o de MongoDB.

`emitido_en` y el latido son horas reales que escribe la reproducción del
Ingestor (`services/ingestor/reproduccion.go`); el tiempo de carrera de los eventos (`t_carrera_ms`) no
se compara con la ventana. Al empezar una simulación, el Ingestor
borra los `emitido_en` de la reproducción anterior de esa carrera: no programes
otra simulación de la misma carrera con un mercado abierto o en observación, porque
ese mercado no podría liquidarse como "No". La regla completa, el contrato con Pagos y las decisiones están en
[`../../documentation/p1/hu-07-liquidacion-apuestas.md`](../../documentation/p1/hu-07-liquidacion-apuestas.md) (documento del P1).

## Mensajes del WebSocket

El front se conecta por el Gateway a `/api/ws` del mismo host (`wss://<host>/api/ws`, ver `services/front/src/api/config.ts`), que llega al Motor como `GET /ws`. El Gateway valida la cookie de sesión con Usuarios y reenvía la identidad firmada en `X-User-Token`; el Motor responde 401 si falta o no es válida. El origen tiene que ser el mismo host de la petición o estar en `ALLOWED_ORIGINS` (si no, 403); los clientes que no son navegador y no mandan `Origin` se aceptan. El navegador envía la cookie solo; el front no tiene que hacer nada extra.

Todo mensaje que envía el motor tiene la misma forma:

```json
{ "type": "mercado_abierto", "payload": { ... } }
```

El front decide qué hacer según `type`. Los tipos están en `internal/ws/mensajes.go`; si agregas uno, ponlo ahí y en esta tabla.

| `type` | A quién | HU | Cuándo |
| --- | --- | --- | --- |
| `posiciones` | todos | HU-05 / HU2-14 | al tomar una simulación nueva, en cada lectura con cambios de posición o de vuelta (foto completa) y, con la simulación `en_curso`, cada 5 s si no salió otra foto |
| `mercado_abierto` | todos | HU-11 (P1) | el administrador abre un mercado |
| `mercado_cerrado` | todos | HU-11 (P1) | termina la ventana de apuestas (empieza la observación) |
| `mercado_liquidado` | todos | HU-07 (P1) | el mercado se resolvió |
| `resultado_apuesta` | solo al usuario | HU-08 / HU2-10 / HU2-11 | se liquidó la apuesta de ese usuario (P1: puntos; P2: tokens en individual, fichas en torneo) |
| `ranking_torneo` | todos | HU2-11 / HU2-13 | cambiaron las fichas de un torneo (tras liquidar sus apuestas), cada 5 s por cada torneo activo y una última vez antes del cierre (HU2-12) |
| `mercado_dinamico` | todos | HU2-08 | el Gestor abre, cierra o resuelve un mercado dinámico, y cada 5 s mientras siga vigente (no reemplaza `mercado_abierto`/`mercado_cerrado`, que siguen siendo del P1) |
| `pista` | todos | HU2-15 | al tomar la simulación programada o en curso, y cada 5 s mientras siga (trazado para el visor) |
| `coordenadas` | todos | HU2-15 | cada vez que avanza el reloj de la simulación en curso (~1 s): x/y de los autos del tramo |

Desde Go:

```go
hub.Difundir(ws.Mensaje{Type: ws.TipoMercadoAbierto, Payload: mercado})
hub.EnviarA(userID, ws.Mensaje{Type: ws.TipoResultadoApuesta, Payload: resultado})
```

El `payload` de cada tipo lo define quien implementa la HU; documéntalo aquí cuando quede listo.

`mercado_abierto` y `mercado_cerrado` (HU-11) llevan el mercado completo, igual que `GET /mercados/actual`:

```json
{
  "type": "mercado_abierto",
  "payload": {
    "id": "6708f1c2a1b2c3d4e5f60718",
    "carrera_id": "9165",
    "pregunta": "¿Habrá algún cambio de posición durante la ventana de observación?",
    "opciones": ["Sí", "No"],
    "estado": "abierto",
    "abre_en": "2026-10-11T15:00:00Z",
    "cierra_en": "2026-10-11T15:00:30Z",
    "observa_hasta": "2026-10-11T15:01:30Z",
    "ahora": "2026-10-11T15:00:00.012Z"
  }
}
```

`ahora` es la hora del servidor al enviar el mensaje: el front calcula con ella el desfase de su reloj para que la cuenta regresiva no dependa del navegador. Igual, quien decide el cierre es el motor (RNF-05). Se propone que `mercado_liquidado` (HU-07) use el mismo payload con `estado: "liquidado"`; el front ya lo escucha así.

`resultado_apuesta` del P1 (HU-08, worker `internal/liquidacion`) se envía solo al dueño de la apuesta, una vez por apuesta, justo después de guardar su resultado en MongoDB:

```json
{
  "type": "resultado_apuesta",
  "payload": {
    "mercado_id": "6708f1c2a1b2c3d4e5f60718",
    "apuesta_id": "6708f1d0a1b2c3d4e5f60720",
    "opcion": "Sí",
    "opcion_ganadora": "Sí",
    "gano": true,
    "puntos_obtenidos": 12.5,
    "puntaje_total": 132.5
  }
}
```

| Campo | Qué es |
| --- | --- |
| `opcion` / `opcion_ganadora` | lo que apostó el jugador y lo que ganó el mercado |
| `gano` | `opcion == opcion_ganadora` |
| `puntos_obtenidos` | `10 + monto × 0,5` si ganó, `0` si perdió; puede tener decimales |
| `puntaje_total` | puntos acumulados del jugador después de esta apuesta (`points_total` de Pagos) |

No lleva saldo porque los tokens apostados no se devuelven y la liquidación no cambia el saldo. Si el jugador no está conectado o el envío falla, el motor solo lo registra en el log: la liquidación sigue y no se reintenta por eso. En un reintento del mercado, las apuestas que ya estaban liquidadas no se vuelven a notificar. Todos los `resultado_apuesta` de un mercado salen antes de su `mercado_liquidado`, así que el front puede concluir que el jugador no apostó si recibe `mercado_liquidado` sin un resultado previo.

En los mercados del P2 (worker `internal/liquidar`, HU2-10) `resultado_apuesta` tiene otro payload (structs `Resultado` y `ResultadoTorneo` de `internal/liquidar/liquidar.go`): `mercado_id`, `apuesta_id`, `pregunta`, `opcion`, `opcion_ganadora`, `gano`, `modo`, `monto` y `multiplicador`, más `pago` y `saldo` (tokens) en `modo: "individual"`, o `fichas_ganadas`, `fichas_perdidas`, `fichas_total` y `puesto` en `modo: "torneo"`.

Por ahora el front no envía mensajes por el WebSocket: las acciones (apostar, abrir mercado) van por REST. Si la conexión se cae, el front debe reconectarse solo (HU-05).

## Mercados (HU-11, P1 heredado)

Ver la nota de «Flujo heredado del P1» en [Estructura](#estructura): estas rutas no tienen camino desde el Gateway.

| Ruta | Quién | Respuesta |
| --- | --- | --- |
| `POST /mercados` | solo admin (401 sin sesión, 403 si no es admin) | `201` con el mercado ya abierto |
| `GET /mercados/actual` | cualquier sesión | `200` con el mercado más reciente (en el estado que esté) o `null` si nunca se abrió uno |

Cuerpo de `POST /mercados`:

```json
{ "pregunta": "¿Habrá algún cambio de posición durante la ventana de observación?", "opciones": ["Sí", "No"], "carrera_id": "9165" }
```

- `carrera_id` es opcional: si no viene se usa la carrera de `carreras` con `creada_en` más reciente (la última que descargó el Ingestor).
- El único tipo de mercado es Sí/No (`cambio_posicion`, lo fija el motor): las opciones deben ser **exactamente `["Sí", "No"]`**, en ese orden, o responde `400`. El front las envía prellenadas.
- Pregunta de 1 a 200 caracteres. Su texto no se valida contra la regla: la liquidación se guía solo por el tipo.
- Errores: `400` validación (el mensaje dice qué corregir), `404` carrera inexistente, `409` ya hay un mercado abierto, `422` no hay ninguna carrera cargada.

Ciclo, siempre con el reloj del servidor:

1. Al abrirlo se guardan `abre_en`, `cierra_en = abre_en + BETTING_WINDOW_SECONDS` y `observa_hasta = cierra_en + OBSERVATION_WINDOW_SECONDS`, y se difunde `mercado_abierto`.
2. En `cierra_en` pasa a `cerrado` y se difunde `mercado_cerrado`. HU-06 además compara `cierra_en` con su propio reloj, así que una apuesta que llega tarde se rechaza aunque el temporizador se atrase.
3. Desde `observa_hasta`, el worker de HU-07 (`liquidacion.Worker`, registrado en `main.go`) liquida el mercado. No usa el gancho `Servicio.Liquidador`: consulta cada 2 s los mercados ya `cerrado` con observación terminada, toma un lease en MongoDB para que dos workers no liquiden el mismo mercado y reintenta si Pagos o MongoDB fallan. Es idempotente, así que tras un reinicio retoma los mercados cerrados sin liquidar.

Solo puede haber un mercado abierto a la vez: lo impide el servicio y, además, un índice único parcial (`uq_un_mercado_abierto`) que el motor crea al arrancar. Si el motor se reinicia, retoma los mercados pendientes: cierra los que vencieron mientras estaba apagado y reprograma los demás.

Antes se probaba con `curl` a `localhost:8080` y la cookie `session`. Eso ya no funciona: el Motor no publica puertos al host y ya no lee la cookie, solo `X-User-Token` firmado por Usuarios (que pone el Gateway, y el Gateway no enruta estas rutas).

## Posiciones en vivo (HU-05 / HU2-14)

El `posiciones.Tablero` (HU-05) mantiene en memoria la carrera en curso y el `posiciones.Difusor` difunde la **foto completa** (todos los pilotos, ordenados) en un mensaje `posiciones`. Lo alimenta `internal/carrera` (HU2-14), que cada 500 ms lee de Mongo la simulación que reproduce el Ingestor:

1. Al tomar una simulación nueva, lee los pilotos de `carreras` y reinicia el tablero. La primera lectura trae todos los eventos de posición hasta el reloj actual, así que un Motor que arranca a mitad de carrera queda al día.
2. En cada lectura aplica los cambios de posición del tramo y difunde **una** foto con la vuelta actual. Si solo cambió la vuelta, también la difunde.
3. Con la simulación `en_curso`, si en 5 s no salió ninguna foto, reenvía la actual. Al terminar la carrera la última foto se queda como está.

El detalle y el contrato con el Ingestor están en [`../../documentation/hu2-14-posiciones-en-vivo.md`](../../documentation/hu2-14-posiciones-en-vivo.md).

Payload de `posiciones`, que también es la respuesta de `GET /posiciones` (sin `emitido_en`):

```json
{
  "type": "posiciones",
  "payload": {
    "carrera_id": "9165",
    "vuelta": 12,
    "total_vueltas": 62,
    "actualizado_en": "2026-10-12T15:00:41.207Z",
    "emitido_en": "2026-10-12T15:00:41.207Z",
    "pilotos": [
      { "posicion": 1, "numero": 16, "codigo": "LEC", "nombre": "Charles LECLERC", "equipo": "Ferrari", "color_equipo": "#E80020", "diferencia": "Líder" },
      { "posicion": 2, "numero": 81, "codigo": "PIA", "nombre": "Oscar PIASTRI", "equipo": "McLaren", "color_equipo": "#FF8000", "diferencia": "—" }
    ]
  }
}
```

| Campo | Qué es |
| --- | --- |
| `vuelta` / `total_vueltas` | `vuelta_actual` y `total_vueltas` de la simulación (el front muestra «Vuelta X/Y», RF-19); se omiten si valen 0 |
| `actualizado_en` | hora **real** del servidor al aplicar el cambio. No es la hora histórica de la carrera: el front descarta fotos más viejas que la que tiene, y con la hora histórica repetir una carrera congelaría la tabla |
| `emitido_en` | hora real del envío por WebSocket, para medir la latencia (RNF-04) |
| `color_equipo` | `carreras.pilotos[].color` (el `team_colour` de OpenF1 que guarda el Ingestor) con `#`; se omite si no viene |
| `diferencia` | `"Líder"` para P1 y `"—"` para el resto: el Ingestor ya guarda los intervalos, pero el tablero todavía no los usa |
| `codigo` / `nombre` | si un piloto no está en `carreras.pilotos`, sale con su número como código y sin nombre |

Si dos pilotos tienen un instante la misma posición (OpenF1 manda los dos lados de un adelantamiento en eventos separados), salen los dos con ella y el siguiente evento lo corrige.

| Ruta | Quién | Respuesta |
| --- | --- | --- |
| `GET /internal/posiciones` | solo el Orquestador (`X-Internal-Service-Token`, 401 sin él) | `200` con la última foto, o `404 {"error": "no hay una carrera en curso"}` si el tablero aún no tomó ninguna simulación desde que arrancó el motor. El front la pide como `GET /api/posiciones` (Gateway → Orquestador → Motor) |
| `GET /posiciones` | cualquier sesión con `X-User-Token` (401 sin ella) | lo mismo; uso histórico, el Gateway no la enruta |

## Visor de pista (HU2-15)

`internal/visor` alimenta el visor de pista (`services/visor`, C# / Blazor). Igual que
HU2-14, solo **lee** lo que el Ingestor dejó en Mongo (RNF-18) y, cada 250 ms:

1. Toma la simulación `programada` o `en_curso`. Si es nueva, lee una vez su **trazado**:
   la vuelta más rápida sin salida de pits (desde la vuelta 2) y las coordenadas
   `ubicacion` de ese piloto en esa vuelta (~360 puntos). Lo difunde como `pista`, y lo
   repite cada 5 s para que un visor que se abre tarde lo reciba sin pedirlo (GET al
   Motor no llega por el Gateway).
2. Con la simulación `en_curso`, lee los eventos `ubicacion` con `t_carrera_ms` en
   `(cursor, simulaciones.t_carrera_ms]`, la misma regla de HU2-14 que evita leer un
   tramo a medias, y los difunde como `coordenadas`. Al tomar una carrera ya empezada, o
   si el cursor se atrasó más de 10 s, salta a los últimos 2 s: al visor solo le sirve
   el presente.

```json
{ "type": "pista", "payload": {
    "simulacion_id": "b5a431bb-…", "carrera_id": "9165", "estado": "en_curso",
    "piloto_referencia": 44, "vuelta_referencia": 47,
    "puntos": [[1053, -305], [1083, -488], …],
    "emitido_en": "2026-11-03T22:22:12.5Z" } }

{ "type": "coordenadas", "payload": {
    "simulacion_id": "b5a431bb-…", "carrera_id": "9165", "t_carrera_ms": 5788711,
    "muestras": [{ "numero": 1, "t": 5787906, "x": -1797, "y": 171 }, …],
    "emitido_en": "2026-11-03T22:22:13.0Z" } }
```

| Campo | Qué es |
| --- | --- |
| `puntos` | `[x, y]` de OpenF1 (la y crece hacia arriba); el visor los ajusta a su lienzo |
| `t_carrera_ms` | hasta dónde llega el tramo; el visor estima con él el reloj de carrera |
| `muestras[].t` | `t_carrera_ms` de cada muestra (~3,7 por segundo y por auto): el visor interpola entre ellas |
| `emitido_en` | hora real del envío, para medir la latencia (RNF-13) |

Con la carrera 9165 cada `coordenadas` lleva 57–95 muestras de 19 autos (3–5 KB por
segundo). La consulta de un tramo usa el índice `{carrera_id, t_carrera_ms}` y tarda ~1 ms.

## Fichas y ranking del torneo (HU2-11)

Las **fichas** del torneo son distintas de los tokens: se reparten al inscribirse
(1000 por jugador), solo sirven dentro del evento y **viven en Redis**, del que
el motor es el único dueño (RNF-18). En PostgreSQL de Pagos solo queda el
resultado final (`chips_final`), que escribe el cierre del evento (HU2-12).

El paquete `internal/fichas` es el almacén de fichas y el ranking:

- **Inicializar** (`Almacen.InicializarTorneo`): al largar el torneo, le da a
  cada jugador sus fichas iniciales. Lo llama el Gestor de estáticas
  (HU2-07) al largar, con la lista de inscritos que devuelve
  `POST /internal/events/{id}/start` de Pagos (HU2-06). Es idempotente:
  repetir la largada no reinicia a nadie.
- **Reservar** (`Almacen.ReservarApuesta`): al apostar en modo torneo (HU2-09)
  se descuentan las fichas. No se restan «a mano»: se guarda la reserva por
  apuesta y se recalcula el total, así un reintento con la misma apuesta no
  descuenta dos veces (RNF-12). Quien llega a 0 fichas no puede apostar.
- **Liquidar** (`Almacen.Liquidar`): al resolver el mercado, una apuesta de
  torneo ganadora recibe `monto × multiplicador` en fichas (en centésimas
  enteras y truncado, igual que `bets.payout` en Pagos) y una perdedora
  nada. El resultado se escribe una sola vez por apuesta y el total se
  recalcula: repetir la liquidación no paga doble.

**Regla de oro de idempotencia:** las fichas nunca se suman con `INCRBY`. Cada
apuesta escribe su resultado una vez (clave por apuesta) y el saldo del jugador
se **recalcula** desde su saldo inicial, sus reservas y los resultados escritos.
Así el componente es seguro ante reintentos, reinicios del motor y dobles
entregas del WebSocket.

Mercados del P2 (Pagos, HU2-10, paquete `liquidar`): por cada mercado cerrado
con ganador, el worker paga las individuales en tokens y, para las de torneo
(`mode=torneo&status=pending`), escribe las fichas en Redis
(`LiquidarYUbicar`), marca la apuesta en Pagos
(`POST /internal/bets/torneo/{id}/settlement`) y avisa al jugador. Al
terminar el mercado difunde `ranking_torneo`. `/liquidated` solo se llama
cuando no queda ninguna pendiente de ningún modo.

- Sin `REDIS_URL` las de torneo quedan pendientes y el mercado espera (nunca
  se liquida un torneo en tokens). Con Redis caído, igual: se reintenta.
- Si Redis responde pero la apuesta no tiene reserva (Pagos la registró y la
  reserva falló sin reintento del jugador), se marca `lost` con 0 fichas: nunca
  se le descontaron. Queda en el log.

El worker del P1 (HU-07, paquete `liquidacion`) sigue con los mercados de Mongo.

Además, mientras haya torneos activos en Redis, `fichas.Difusor` reenvía su
`ranking_torneo` cada 5 s (HU2-13), para quien recarga `/carrera`. El `botin`
lo lee de Pagos (`GET /internal/events/{id}`).

Al cambiar las fichas de un torneo, el motor difunde el **ranking** por
WebSocket (RF-18, cambio en pantalla en < 1 s, RNF-13):

```json
{
  "type": "ranking_torneo",
  "payload": {
    "evento_id": "b3f1…",
    "min_apostado": 500,
    "botin": 400,
    "actualizado_en": "2026-10-31T15:10:00.123Z",
    "emitido_en": "2026-10-31T15:10:00.124Z",
    "filas": [
      { "puesto": 1, "usuario_id": "u2", "fichas": 1450, "apostado": 600, "avance_pct": 100, "elegible": true },
      { "puesto": 2, "usuario_id": "u1", "fichas": 700, "apostado": 300, "avance_pct": 60, "elegible": false }
    ]
  }
}
```

| Campo | Qué es |
| --- | --- |
| `puesto` | lo comparten los empatados y el siguiente grupo toma el puesto que sigue (p. ej. `1,1,2`), igual que el reparto del botín (HU2-12) |
| `fichas` | saldo actual de fichas del jugador |
| `apostado` | fichas comprometidas en apuestas; no baja aunque la apuesta pierda |
| `avance_pct` | `apostado` frente al mínimo para ser elegible (0..100, topado en 100) |
| `elegible` | ya apostó el mínimo (`EVENT_MIN_WAGER_PCT` de las fichas iniciales) para entrar al reparto |
| `min_apostado` | fichas que hay que apostar para ser elegible (techo del porcentaje) |

Cuando la apuesta liquidada fue de torneo, `resultado_apuesta` (que llega solo
al dueño, HU-08) trae además `modo: "torneo"`, `fichas_ganadas`, `fichas_perdidas`,
`fichas_total` y `puesto` en lugar de tokens (RF-17).

Detalle completo, claves de Redis y decisiones en
[`../../documentation/hu2-11-fichas-ranking.md`](../../documentation/hu2-11-fichas-ranking.md).

**Cierre del torneo (HU2-12).** `Almacen.CerrarTorneo(evento, pagos)` lee las
fichas finales de Redis, las envía a Pagos (`POST /internal/events/{id}/close`,
cliente `fichas.PagosCierreHTTP`) y solo si Pagos confirma el reparto borra las
claves del torneo. Si Pagos falla, Redis queda intacto y el cierre se puede
repetir (Pagos es idempotente).

Lo llama el worker de `internal/cierre` (cada 5 s, solo con Redis). Por cada
torneo con fichas en Redis (`Almacen.EventosActivos`):

1. lee el evento en Pagos (`race_key`, `tournament_status`); cancelado → nada;
2. la última simulación de esa carrera en Mongo tiene que estar `finalizada`
   (misma fuente que HU2-14);
3. `GET /internal/events/{id}/pendientes` de Pagos tiene que dar
   `mercados_sin_liquidar = 0` y `apuestas_torneo_pending = 0`;
4. difunde el `ranking_torneo` final y llama a `CerrarTorneo` una vez.

Si falta algo espera a la siguiente vuelta; nunca cierra antes. Los eventos ya
cerrados quedan en memoria para no volver a llamar a Pagos; tras un reinicio
Redis ya está limpio y el evento no reaparece. Un torneo cancelado (<4
inscritos) o un Motor sin Redis no tienen fichas: el worker no hace nada.

**Dependencias.** El cierre espera a que **todos** los mercados del evento estén
`liquidado`. La estática "ganador" la resuelve HU2-07 (`internal/estaticas`) al
terminar la carrera y la paga HU2-10; si la simulación queda `fallida`, la
estática queda sin resolver y el torneo no se cierra solo. La largada
(`POST /internal/events/{id}/start` + `InicializarTorneo`) también la hace HU2-07.
Ver [`../../documentation/hu2-12-reparto-botin.md`](../../documentation/hu2-12-reparto-botin.md).

## Apuestas dinámicas (HU2-08)

`internal/dinamicas` abre solo los mercados de «Sí / No» durante la carrera.
Catálogo, reglas y justificación en
[`../../documentation/hu2-08-apuestas-dinamicas.md`](../../documentation/hu2-08-apuestas-dinamicas.md).

```
MongoDB (Ingestor escribe, el Motor solo lee)
  simulaciones.t_carrera_ms = reloj · eventos_carrera (cursor, reloj]
        │ worker cada 500 ms
        ▼
Gestor (dominio puro, determinista) ─▶ Crear · Cerrar · Resolver
        │                                   │
        ▼                                   ▼
WebSocket "mercado_dinamico"        Pagos /internal/markets (kind = dinamica)
                                            └─▶ HU2-10 liquida
```

- **`event_id` = `_id` de la simulación** (acordado con HU2-07): el Gestor de
  estáticas crea el evento en Pagos con ese id. Mientras no exista, crear
  responde 404 y el worker reintenta en cada tick sin avanzar.
- `market_id` = UUIDv5 de `simulacion|plantilla|t0`; `opens_at` y `closes_at`
  salen de `iniciada_en + (t − t_inicio_ms)`. Así, reprocesar la misma
  simulación da exactamente los mismos datos y Pagos responde 200.
- Al arrancar a mitad de carrera se reprocesa desde el inicio. Un mercado
  cuyo `race_close` ya pasó se crea `programado` y se cierra (nunca queda
  abierto). La recuperación no se difunde.
- Una simulación que ya estaba terminada al verla se procesa una sola vez; si
  una acción falla, se loguea y se abandona. Si aparece otra simulación, se
  cierra lo que dejó abierto la anterior.
- **Reenvío del abierto:** mientras haya un mercado dinámico abierto, el
  worker vuelve a difundir el mismo `mercado_dinamico` (status `abierto`) cada
  5 s de hora real, para que quien entra o recarga la página lo vea sin
  esperar al siguiente cambio. Solo en simulaciones `en_curso`, solo si su
  `Crear` ya se aplicó en Pagos y se anunció en vivo (lo recuperado al arrancar
  el Motor no se anuncia) y mientras el reloj de carrera no llegue a
  `race_close`; deja de reenviarlo al aplicarse el `Cerrar`. La hora real solo
  decide cuándo reenviar: abrir y cerrar los decide el tiempo de carrera (RNF-19).
  Si no hay uno abierto, reenvía igual el último cerrado o resuelto hasta que
  abra el siguiente (HU2-13), solo con la simulación `en_curso`.
- `GET /internal/dinamica-actual` (solo el Orquestador, `X-Internal-Service-Token`)
  devuelve el mismo payload del mercado vigente, o 404 si no hay; el front lo
  pide como `GET /api/dinamica-actual` al cargar.
- Usa `BETTING_WINDOW_SECONDS` y `OBSERVATION_WINDOW_SECONDS`, en tiempo de carrera.

Payload de `mercado_dinamico` (`status` es `abierto` o `cerrado`;
`winning_option` solo llega al resolver). `closes_at` (ISO, UTC) es el mismo
que se guarda en Pagos (`iniciada_en + (race_close − t_inicio_ms)`): sirve
para la cuenta regresiva del front. Quien decide el cierre es el Motor con el
tiempo de carrera; `race_close_s` es ese mismo cierre en segundos de carrera.

```json
{
  "type": "mercado_dinamico",
  "payload": {
    "market_id": "75f33557-0ff4-5b93-9017-4c8f8a27746e",
    "event_id": "<_id de la simulación>",
    "template": "cambio_lider",
    "question": "¿Habrá un líder distinto de VER al terminar el próximo minuto?",
    "options": [{ "opcion": "Sí", "multiplicador": 3.5 }, { "opcion": "No", "multiplicador": 1.25 }],
    "status": "cerrado",
    "race_close_s": 130,
    "closes_at": "2026-11-02T20:02:10Z",
    "winning_option": "No"
  }
}
```

Logs para seguir la demo (`docker compose logs -f motor | grep HU2-08`): cada
acción sale con plantilla, `market_id` y t de carrera.

## Correr y probar

```bash
docker compose up --build motor      # desde la raíz del repo
cd services/motor && gofmt -l . && go vet ./... && go test ./...
```

CI (`.github/workflows/ci.yml`) corre `go vet ./...`, `go build ./...` y `go test ./... -race -count=1`. Las pruebas usan dobles en memoria: no necesitan MongoDB, Redis ni Pagos.
