# HU2-11 — Fichas y ranking del torneo

## Resumen

En el torneo multijugador cada inscrito juega con **fichas** (distintas de los
tokens: se reparten al inscribirse, solo valen dentro del evento y no se
compran). Esta historia hace que, al resolverse un mercado, las apuestas de
torneo se paguen en fichas y que todos vean el ranking actualizado en vivo, con
una barra que marca cuánto lleva apostado cada quien frente al mínimo que lo
hace elegible para el reparto del botín (HU2-12).

Las fichas **viven en Redis**, del que el Motor es el único dueño (RNF-18). En
PostgreSQL de Pagos solo queda el resultado final (`chips_final`,
`chips_wagered`), que escribe el cierre del evento (HU2-12).

## Qué cubre

| ID | Requisito |
| --- | --- |
| RF-15 | Una apuesta de torneo ganadora recibe `fichas × multiplicador`; una perdedora, nada. El saldo en tokens no cambia |
| RF-18 | Los inscritos ven fichas, puesto, botín y la barra de avance hacia el mínimo apostado, en vivo |
| RF-17 (parte torneo) | Al liquidarse, el jugador recibe por WebSocket sus fichas ganadas o perdidas y su nuevo puesto |
| RNF-12 | Idempotencia: repetir una liquidación o apostar desde dos navegadores no duplica fichas. En Redis las fichas se escriben, no se suman |
| RNF-13 | El ranking cambia en pantalla en menos de 1 s |

Componentes: Motor (Go), Redis, Front (tipos del contrato en
`services/front/src/api/tipos.ts` y el panel `src/torneo/PanelRanking.tsx`, montado
en `/carrera`).

## Dónde encaja (fronteras con el equipo)

El torneo lo construyen varias personas; esta HU es dueña del **almacén de
fichas y el ranking**. Las fronteras acordadas (reparto del Prototipo 2 y PR #26
de Michael):

```
HU2-06 (Michael, Pagos)        HU2-09 (Michael, Motor)        HU2-11 (esta HU)
  largar el torneo               apostar en modo torneo         liquidar en fichas
  POST …/start → players    →    ReservarApuesta (descuenta) →  Liquidar (acredita)
                                                                 + difundir ranking
                                       HU2-12 (reparto): lee el estado final y lo
                                       lleva a event_entries, luego limpia Redis
```

- **HU2-06 (largada):** `POST /internal/events/{id}/start` de Pagos devuelve la
  lista de inscritos (`players`) e `initial_chips`. Con eso el Motor inicializa
  las fichas (`Almacen.InicializarTorneo`). La doc de Michael lo dice explícito:
  «las fichas viven en Redis; `players` de la largada dice a quién crearle
  `initial_chips`».
- **HU2-09 (apostar):** al confirmar una apuesta de torneo, el flujo de apuestas
  primero la registra en Pagos (`POST /internal/bets/torneo`, que aplica una por
  mercado y mercado abierto) y después llama a `Almacen.ReservarApuesta` para
  descontar las fichas. Los dos pasos son idempotentes por `bet_id`: un
  reintento del front completa lo que haya quedado a medias.
- **HU2-12 (reparto):** el worker de `internal/cierre` llama a
  `Almacen.CerrarTorneo`, que envía las fichas finales a Pagos
  (`POST /internal/events/{id}/close`, Pagos las guarda en `event_entries`) y solo
  si Pagos confirma borra las claves del evento (RF-16: «Redis se limpia»).

La largada (ver que la simulación pasó a `en_curso` y llamar al `start`) la hace
el Gestor de estáticas de HU2-07 (`internal/estaticas`), que después llama a
`InicializarTorneo` con los `players` que devuelve Pagos.

## Cómo funciona

Los mercados del P2 (los que viven en Pagos) los liquida el worker de HU2-10
(`internal/liquidar`, cada 5 s). Después de pagar las individuales en tokens, lista
las apuestas `mode=torneo&status=pending` del mercado y, por cada una, escribe las
fichas en Redis (`Almacen.LiquidarYUbicar`, vía el adaptador de `main.go` que cumple
`liquidar.Fichas`), marca la apuesta en Pagos
(`POST /internal/bets/torneo/{id}/settlement`) y envía `resultado_apuesta` con
fichas y puesto. Al terminar el mercado difunde el ranking una vez. Si la apuesta
no tiene reserva en Redis, se marca `lost` con 0 fichas (nunca se le descontaron).
Detalle en [`hu2-10-liquidacion-individual.md`](hu2-10-liquidacion-individual.md).

El worker del P1 (HU-07, `internal/liquidacion`, mercados de MongoDB) también
tiene una rama de torneo. Por cada apuesta del mercado decide según el **modo**
del contexto guardado en MongoDB. Ningún flujo actual guarda `modo: "torneo"` en
`apuestas_contexto` (el `POST /apuestas` del P1 solo hace individuales), así que en
la práctica esa rama no se ejecuta:

```
            ┌─ modo = individual ─▶ Pagos.Liquidar (tokens)      [HU-07, sin cambios]
apuesta ────┤
            └─ modo = torneo ─────▶ fichas.Almacen.Liquidar (Redis) + resultado + ranking
```

- **Individual:** exactamente igual que antes (puntos a Pagos). No se tocó esa
  ruta salvo para dejarla pasar.
- **Torneo:** se paga en fichas, se marca el contexto como liquidado en MongoDB
  (con `puntos = 0`, el torneo no usa puntos) y se envía `resultado_apuesta` con
  fichas y puesto. Tras liquidar todas las apuestas de torneo del mercado, se
  difunde el ranking una vez.

### Idempotencia (RNF-12), la decisión central

Las fichas **nunca se suman** con un incremento ciego. El esquema es:

1. Cada apuesta escribe su **reserva** (lo apostado) una sola vez.
2. Cada liquidación escribe su **resultado** (ganó/perdió y fichas pagadas) una
   sola vez.
3. El saldo del jugador se **recalcula** siempre:
   `saldo = inicial − Σ reservas + Σ pagos de apuestas resueltas`.

Así, repetir una liquidación, reintentar una apuesta o reprocesar un mercado tras
un reinicio del Motor deja las fichas idénticas. Es el equivalente en Redis de la
idempotencia por `idempotency_key` que Pagos usa para los tokens.

### Ranking y barra de avance (RF-18, RNF-13)

El ranking ordena a los inscritos por fichas (mayor a menor). Cada grupo
empatado ocupa un solo puesto y el siguiente grupo toma el puesto que sigue
(1,1,1,2), como dice el enunciado: «si tres empatan en el 1.º, … el siguiente
jugador es el 2.º». Es la misma regla con la que reparte el botín HU2-12. La barra de avance compara las fichas apostadas con el mínimo
(`EVENT_MIN_WAGER_PCT` de las fichas iniciales, 50 % por defecto, redondeado
hacia arriba): al alcanzarlo el jugador es `elegible` para el reparto. Se
difunde por WebSocket con el mismo patrón que la tabla de posiciones de HU-05
(foto completa, `emitido_en` para medir la latencia).

## Claves de Redis

El Motor es el único que escribe estas claves. Prefijo por evento para poder
limpiarlas todas al cerrar (HU2-12).

| Clave | Tipo | Contenido |
| --- | --- | --- |
| `torneo:{evento}:inicial` | String | fichas iniciales; su existencia marca «torneo activo» |
| `torneo:{evento}:inscritos` | Set | `usuario_id` de cada inscrito |
| `torneo:{evento}:apuestas:{usuario}` | Set | `apuesta_id` de ese usuario |
| `torneo:{evento}:reserva:{apuesta}` | Hash | usuario, monto, opción, multiplicador |
| `torneo:{evento}:resultado:{apuesta}` | Hash | ganó (0/1), fichas pagadas |
| `torneo:{evento}:fichas` | Hash | `usuario → saldo` (cache del ranking, recalculada) |
| `torneo:{evento}:apostado` | Hash | `usuario → apostado` (cache del ranking, recalculada) |

Las dos últimas son **cache derivada**: se reescriben en cada recálculo a partir
de reservas y resultados, nunca con `INCRBY`. Las claves expiran a las 24 h por
si HU2-12 no alcanza a limpiarlas (una carrera dura minutos).

> Convención a compartir con Michael (HU2-09): si su flujo de apuesta escribe o
> lee fichas, debe hacerlo solo a través de `internal/fichas` (no tocar estas
> claves directamente), para que la idempotencia por recálculo se mantenga. Si
> Michael ya definió otro esquema de claves, se reconcilia cambiando únicamente
> `internal/fichas/redis.go` (la lógica y el contrato Go no cambian).

## API interna (Go) que expone esta HU

En `services/motor/internal/fichas`:

| Operación | Para quién | Qué hace |
| --- | --- | --- |
| `Almacen.InicializarTorneo(evento, jugadores, fichasIniciales)` | largada (HU2-06/07) | da fichas iniciales a cada inscrito; idempotente |
| `Almacen.ReservarApuesta(evento, Reserva)` | apostar torneo (HU2-09) | descuenta fichas; rechaza sin saldo o con contenido distinto |
| `Almacen.Liquidar(evento, apuesta, ganó)` | worker de liquidación | acredita `monto × multiplicador` (el de la reserva) si ganó; idempotente |
| `Almacen.LiquidarYUbicar(…)` | workers de liquidación (vía adaptador) | lo anterior + fichas totales y puesto, para `resultado_apuesta` |
| `Almacen.Estados(evento)` | apostar torneo (HU2-09) | fichas y apostado de cada inscrito |
| `Almacen.EventosActivos()` | cierre (HU2-12) y reenvío del ranking | eventos con torneo en Redis |
| `Almacen.CerrarTorneo(evento, pagos)` | cierre (HU2-12) | envía las fichas finales a Pagos y, si confirma, limpia Redis |
| `Almacen.Limpiar(evento)` | `CerrarTorneo` | borra todas las claves del evento |
| `Difusor.Difundir(evento)` | workers y cierre | arma y difunde el ranking por WebSocket (el `botin` lo pide a Pagos, `GET /internal/events/{id}`) |
| `Difusor.Run(ctx, ReenvioRanking)` | `main.go` (HU2-13) | reenvía el ranking de cada torneo activo cada 5 s |

Los workers usan interfaces que el adaptador de `main.go` cumple con el `Almacen`:
`liquidar.Fichas` (HU2-10) y `liquidacion.LiquidadorTorneo` (P1). Así `fichas` no
importa a ninguno de los dos (sin ciclo) y el torneo es **opcional**: sin Redis el
motor funciona igual.

## Contrato WebSocket

- Mensaje nuevo `ranking_torneo` (difusión a todos). Payload en el README del
  Motor y en `services/front/src/api/tipos.ts` (`RankingTorneo`).
- `resultado_apuesta` de torneo (worker de HU2-10) lleva `modo: "torneo"`,
  `fichas_ganadas`, `fichas_perdidas`, `fichas_total` y `puesto` en lugar de
  tokens. En el worker del P1 (HU-08), los campos de torneo (`modo`,
  `fichas_ganadas`, `fichas_total`, `puesto`) son opcionales y en individual no
  aparecen.

## Decisiones

1. **Dueño del almacén de fichas = esta HU.** El reparto da las fichas/Redis al
   Motor. En vez de esperar a HU2-09, esta HU entrega el componente completo y
   expone la API que HU2-09 consumirá. Desacopla el trabajo y respeta RNF-18.
2. **Recalcular en vez de sumar.** Es la forma de cumplir RNF-12 sin
   transacciones distribuidas: escribir el resultado por apuesta (idempotente) y
   derivar el total. Sobrevive a reintentos y reinicios.
3. **Modo en el contexto de la apuesta (cambio aditivo).** El contexto en
   MongoDB gana `modo`, `multiplicador` y `evento_id`, opcionales y con valor
   por defecto individual. Un contexto viejo se sigue liquidando como antes.
   Esto toca código que también usa HU2-06/09 (Michael); se hizo aditivo a
   propósito para que un merge no entre en conflicto. Si Michael guarda el modo
   con otro nombre, se ajusta solo el decodificador de `liquidacion/mongo.go`.
4. **Liquidador de torneo opcional en el worker.** Se inyecta con
   `Worker.ConLiquidadorTorneo` después de `NuevoWorker`; sin él, el worker se
   comporta como hoy. El cambio en `liquidacion.go` es mínimo y localizado para
   no chocar con el trabajo de otros en ese archivo.
5. **Puntos = 0 al liquidar torneo en MongoDB.** El contexto se marca liquidado
   para no reprocesarlo, pero el torneo no usa puntos; el valor real vive en
   Redis. La validación de coherencia de puntos de HU-07 se omite para torneo.

## Manejo de errores e idempotencia

- Reservar o liquidar la misma apuesta dos veces no cambia las fichas.
- Reservar con otro monto/opción sobre una apuesta ya existente se rechaza
  (`ErrReservaIncompatible`): protege contra claves reutilizadas con otro
  contenido.
- Sin fichas suficientes la apuesta se rechaza (quien llega a 0 no apuesta).
- Si el envío del WebSocket falla (jugador desconectado, hub detenido) solo se
  registra en el log: las fichas ya quedaron en Redis y no se reintenta por eso.
- Sin `REDIS_URL` el torneo queda deshabilitado y las apuestas de torneo quedan
  reintentables; nunca se liquida un torneo en tokens.

## Pruebas ejecutadas

En `services/motor`, dentro de un contenedor `golang:1.25-alpine`:

```
go build ./...   # compila
go vet ./...     # sin observaciones
go test ./...    # todos los paquetes OK, incluidos internal/fichas e internal/liquidacion
```

Pruebas nuevas (`internal/fichas`):

- `fichas_test.go`: inicialización idempotente; reserva que descuenta una sola
  vez aun con reintento; rechazo por contenido distinto; rechazo sin fichas;
  liquidación que paga `monto × multiplicador` y no paga doble; perdedora que no
  devuelve nada; liquidar sin reserva; torneo no activo.
- `ranking_test.go`: orden por fichas; empates que comparten puesto y el
  siguiente grupo toma el puesto que sigue (1,1,1,2);
  elegibilidad y barra de avance (0 %, 50 %, 100 % y tope); redondeo hacia
  arriba del mínimo.

Las pruebas usan un doble en memoria de `Store`, así que no necesitan Redis. La
ruta real contra Redis se valida en la integración con Docker Compose (pendiente
de la demo conjunta).

## Límites conocidos

- La **reserva de fichas al apostar** la hace HU2-09 (`internal/apostar`, con el
  adaptador `fichasApuesta` de `main.go`), que guarda el `multiplicador` en la
  reserva. Si una reserva no lo tuviera, la apuesta ganadora pagaría 0.
- Recrear la base/estado: las claves de Redis se limpian con
  `Almacen.CerrarTorneo` (HU2-12) o expiran a las 24 h; para una demo limpia,
  `docker compose down -v`.

## Requisitos de referencia

Pagar las apuestas de torneo en fichas (`monto × multiplicador` si acierta, nada
si falla) sin tocar el saldo en tokens; mantener un ranking por fichas
actualizado en vivo (< 1 s) con empates y una barra hacia el mínimo del 50 %
apostado; y garantizar que repetir liquidaciones o apostar dos veces no duplica
fichas, escribiendo el resultado por apuesta y recalculando el total en Redis.
