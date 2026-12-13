# Escenario C4 — Circuit Breaker (T4-06, C4)

**Dueño:** William
**Patrón:** Circuit Breaker (`sony/gobreaker` v2.4.0)
**Tácticas (Bass, disponibilidad):** *Timeout* (categoría **detect faults**) y *Removal from service* (categoría **prevent faults**)
**Atributo de calidad:** Confiabilidad (tolerancia a fallas)
**Rama de trabajo:** `p4/circuit-breaker`

> Contenido:
> 1. El escenario de calidad en sus seis partes.
> 2. El problema de la arquitectura actual, sobre las vistas C&C y de despliegue.
> 3. Evidencia antes ([`antes/README.md`](antes/README.md)).
> 4. La táctica y el patrón, y su implementación.
> 5. La misma prueba repetida: evidencia después ([`despues/README.md`](despues/README.md)).
> 6. Qué cambia en las vistas.

---

## 1. Escenario de calidad

| Parte | Valor |
|---|---|
| **Fuente** | El servicio de Pagos |
| **Estímulo** | Pagos se cuelga: acepta conexiones pero no responde |
| **Artefacto** | Orquestador (cliente interno hacia Usuarios, Pagos y Motor) y Motor (sus clientes hacia Pagos) |
| **Entorno** | Operación normal, con carga constante de jugadores (17 peticiones/s) y un WebSocket abierto |
| **Respuesta** | Tras pocos fallos el sistema deja de llamar a Pagos y responde 503 de inmediato. Las rutas que no dependen de Pagos siguen igual. Cuando Pagos vuelve, el sistema se recupera solo |
| **Medida** | p95 de las rutas de Pagos por debajo de 100 ms con Pagos caído (antes 9,6 s); peticiones colgadas a la vez; recuperación en ≤ 30 s sin reiniciar nada; 0 cortes del WebSocket |

---

## 2. El problema (antes)

### Sobre la vista C&C

El Orquestador llama a Pagos por un conector HTTP síncrono (`internal/interno`). Cada intento espera hasta
**3 s** y las llamadas idempotentes se repiten hasta **3 veces** (esperas de 200 y 400 ms). Con Pagos colgado,
cada petición de un jugador tarda `3 × 3 s + 0,6 s ≈ 9,6 s` en recibir el 503. Durante ese tiempo ocupa una
conexión del Gateway y una goroutine del Orquestador.

El conector no recuerda nada entre peticiones: la petición número 500 vuelve a esperar 9,6 s, igual que la
primera, aunque las 499 anteriores ya mostraron que Pagos no responde.

El Motor tiene siete clientes hacia Pagos (apostar, liquidar, estáticas, dinámicas, cierre del torneo, cierre
de fichas y botín). Cada uno tiene su propio timeout (2 a 10 s), ninguno tiene corte, y los workers los usan
en cada vuelta.

### Sobre la vista de despliegue

Pagos es una sola instancia, y lo mismo pasa con el Orquestador y el Motor. Mientras Pagos no responde, las
peticiones de los jugadores se acumulan en esos procesos.

### Riesgo

La falla de un servicio se propaga hacia quien lo llama: los jugadores esperan casi 10 s por un error y los
recursos se gastan en peticiones que no pueden terminar bien.

---

## 3. Evidencia antes

Detalle y comandos en [`antes/README.md`](antes/README.md). Resumen (Pagos colgado del segundo 20 al 80):

| Medida | Antes |
|---|---|
| p95 `GET /api/billetera` (→ Pagos) | **9,61 s** |
| p95 `POST /api/billetera/compras` (→ Pagos) | **9,62 s** |
| p95 `GET /api/posiciones` (→ Motor) | 17,8 ms, 0 % de fallos |
| Peticiones en vuelo Gateway → Orquestador (máx.) | **115** |
| Conexiones Orquestador → Pagos (máx.) | **109** |
| Usuarios virtuales de k6 a la vez (máx.) | 115 |
| Cortes del WebSocket | 0 |

---

## 4. Táctica, patrón e implementación

**Tácticas.**
- *Timeout* (detect faults): el timeout por intento que ya existía detecta la falla.
- *Removal from service* (prevent faults): tras 5 fallos seguidos, Pagos se saca de servicio durante 30 s, se
  le deja de llamar y quien lo necesita recibe 503 al instante.

**Patrón Circuit Breaker.** Tiene tres estados:

```
          5 fallos seguidos                    pasan 30 s
cerrado ───────────────────▶ abierto ─────────────────────▶ semiabierto
   ▲                           ▲                                  │
   │      la llamada de prueba │ falla                            │
   │                           └──────────────────────────────────┤
   └──────────────────────────────────────────────────────────────┘
                         la llamada de prueba responde
```

| Decisión | Valor | Por qué |
|---|---|---|
| Qué cuenta como fallo | Error de red, timeout, 502, 503, 504 | Los mismos casos que ya se reintentaban. Un 4xx o un 500 son respuestas del servicio, no caídas |
| Umbral | 5 fallos **seguidos** | Un éxito en medio reinicia la cuenta, para no abrir por errores sueltos |
| Tiempo abierto | 30 s | El valor que pide el roadmap; está en `circuito.TiempoAbierto` |
| Semiabierto | 1 llamada de prueba | Las demás reciben 503 mientras la prueba no termine |
| Reintentos | Se quedan en el código (decisión 2 del roadmap, ver D2) | Si el circuito está abierto, `interno.Cliente` **no reintenta** |
| Cancelaciones | No cuentan | Si el jugador cierra la conexión, eso no dice nada de la salud de Pagos |

**Implementación.** El circuito es un `http.RoundTripper` (paquete `internal/circuito`): el cliente HTTP lo usa
como transporte y el resto del código no cambia.

| Servicio | Dónde | Circuitos |
|---|---|---|
| Orquestador | `services/orquestador/internal/circuito/`, conectado en `interno.Nuevo` | Uno por destino: `usuarios:8001`, `pagos:8000`, `motor:8080`. Si Pagos cae, Usuarios y el Motor siguen con su circuito cerrado |
| Motor | `services/motor/internal/circuito/` (copia: son módulos de Go distintos), conectado en `main.go` | **Uno compartido** por los siete clientes hacia Pagos: lo que aprende un worker les sirve a todos |

Cada cambio de estado queda en el log:

```
circuito hacia pagos:8000: cerrado -> abierto
circuito hacia pagos:8000: abierto -> semiabierto
circuito hacia pagos:8000: semiabierto -> cerrado
```

**Header `X-Dependencia-Caida`.** Si Pagos está caído, el Motor responde 503 a `POST /internal/apuestas`. Sin
este header, el Orquestador contaría ese 503 como una falla *del Motor*, abriría también ese circuito y cortaría
`/api/posiciones` y `/api/dinamica-actual`, que no dependen de Pagos. Por eso el Motor marca así los 503 que
vienen de otra dependencia (`pagos` en apuestas, `redis` en `/internal/torneos/...`), y el circuito no los cuenta:
el Motor sí respondió.

**Pruebas unitarias** (`go test ./...` en los dos servicios, también con `-race`): apertura tras N fallos,
fallo inmediato sin tocar la red, timeout y error de red como fallos, 4xx y 500 que no abren, un éxito que
reinicia la cuenta, recuperación por semiabierto, semiabierto que vuelve a abrir, cancelación que no cuenta,
log de transiciones, header de dependencia; en `interno`: no reintenta con el circuito abierto (< 100 ms) y un
circuito por destino; en el Motor: el header en apuestas y torneos.

---

## 5. Evidencia después

Detalle y comandos en [`despues/README.md`](despues/README.md). La misma prueba, con la misma carga:

| Medida | Antes | Después |
|---|---|---|
| p95 `GET /api/billetera` | 9,61 s | **27 ms** |
| p95 `POST /api/billetera/compras` | 9,62 s | **64 ms** |
| p95 `GET /api/posiciones` (no depende de Pagos) | 17,8 ms | 19,8 ms (0 % de fallos en ambos) |
| Peticiones en vuelo Gateway → Orquestador (máx.) | 115 | **30** (solo los primeros ~3 s, antes de abrir) |
| Conexiones Orquestador → Pagos (máx.) | 109 | 30 |
| Usuarios virtuales de k6 a la vez (máx.) | 115 | 33 |
| Pagos detectado como caído | nunca | a los **3 s** de colgarse |
| Recuperación tras volver Pagos | — | **6 s**, sola (semiabierto → cerrado) |
| Cortes del WebSocket | 0 | 0 |

![p95 de la billetera por segundo](c4-latencia.png)

![Peticiones en vuelo](c4-en-vuelo.png)

**La tasa de fallos sube (43 % → 55 % en billetera).** Es esperado: el circuito cambia esperas largas por 503
inmediatos. En el antes, las peticiones colgadas cuando Pagos volvió (segundo 80) terminaron bien, pero tarde, y
otras no llegaron a lanzarse porque k6 se quedó sin usuarios virtuales (77 iteraciones descartadas, 7 en el
después). Con Pagos caído ninguna de las dos versiones puede cobrar una compra; la diferencia es cuánto le
cuesta al jugador y al sistema enterarse.

**Pico en el segundo ~57.** Es la llamada de prueba del semiabierto (30 s después de abrir): espera su timeout
de 3 s, falla y el circuito vuelve a abrirse. Así se comprueba que el circuito no se cierra mientras Pagos
sigue colgado.

---

## 6. Qué cambia en las vistas

- **C&C.** Los conectores Orquestador → Usuarios, Orquestador → Pagos y Orquestador → Motor llevan un circuit
  breaker cada uno, y el conector Motor → Pagos lleva uno compartido por sus siete clientes. Se anota el header
  `X-Dependencia-Caida` en el conector Orquestador → Motor.
- **Despliegue.** Sin cambios: el breaker vive dentro de los procesos. Con el D1 (3 réplicas del Orquestador)
  cada réplica tiene sus propios circuitos y cada una abre tras sus propios 5 fallos.

---

## Pendiente y limitaciones

- **Evidencia en Kubernetes.** Esta evidencia se tomó en Compose, como permite el roadmap mientras se desarrolla.
  Cuando Pagos esté en el cluster (T4-05), se repite con `scripts/correr_c4.sh` adaptado o a mano:
  - `kubectl scale deploy pagos --replicas=0` hace que Pagos falle **rápido** (el Service no tiene endpoints y
    la conexión se rechaza). El breaker igual quita los reintentos (600 ms por petición), pero el caso que más
    cuesta es Pagos **colgado**.
  - Para reproducir el colgado hay que congelar el proceso **desde el nodo** donde corre el pod (desde adentro
    no sirve: el PID 1 de un contenedor ignora SIGSTOP): `sudo pkill -STOP -f 'uvicorn app.main:app'` y luego
    `-CONT`. Es lo mismo que hace `docker pause`. La readiness probe saca el pod del Service tras sus fallos, y
    mientras tanto el circuito ya lo cortó. Ojo: en ese nodo también corre `pagos-consumer`, que es otro
    comando (`python -m app.consumer`) y no lo toca este `pkill`.
- **Con la malla (D2).** Si Linkerd responde 503 porque no hay endpoints, el circuito lo cuenta como fallo. Los
  reintentos siguen solo en el código (ServiceProfiles sin reintentos), así que no se multiplican.
- **Con el Hot Spare (C1).** Con 3 réplicas de Pagos, la caída de un pod casi no abre el circuito: el Service
  reparte entre las demás. El breaker cubre la falla del servicio completo, que es la que el C1 no evita.
