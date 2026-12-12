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

---

# PARTE I: ARQUITECTURA DEL PROTOTIPO 4 (P4)

## 1. Escenario de Calidad I1: Interoperabilidad (Patrón Adapter)

Para el P4, este componente asume la responsabilidad del escenario de interoperabilidad. El sistema externo (OpenF1) es una caja negra que puede cambiar sus contratos o enviar datos corruptos. Si el Ingestor no está preparado, un solo JSON malformado puede detener la ingesta de toda la carrera.

### 1.1. Táctica y Patrón Aplicado
*   **Patrón:** Adapter (Adaptador).
*   **Táctica (Bass):** Tailor Interface (Manage Interfaces).
*   **Implementación:** El archivo `openf1.go` actúa como el Adapter. Se reemplazó la lectura monolítica del JSON por un procesamiento registro por registro utilizando `json.RawMessage`.

### 1.2. Problema en la Arquitectura Anterior (Evidencia "Antes")
Anteriormente, la función `pedir` ejecutaba `json.Unmarshal(cuerpo, &filas)` sobre todo el arreglo. Si OpenF1 enviaba un arreglo de 100 registros y **solo uno** era defectuoso (por ejemplo, un `driver_number` llegaba como texto en lugar de número), la deserialización fallaba por completo. El sistema abortaba la ingesta, lanzaba un `panic` y el proceso moría, dejando el sistema sin capacidad de descargar los datos restantes.

*(Insertar captura de pantalla de la terminal mostrando el error)*
`![Evidencia Antes - Colapso del sistema](evidencias/i1/antes.png)`

```text
❌ ERROR FATAL: El sistema colapsó y detuvo la ingesta:
json: cannot unmarshal string into Go value of type main.Registro
```

### 1.3. Solución Implementada (Evidencia "Después")
Se refactorizó el Adapter para que atrape el arreglo raíz y luego itere sobre cada registro individual. Si un registro falla al ser parseado, el Adapter:
1. Atrapa el error sin hacer `panic`.
2. Registra el fallo en el log con la etiqueta `[I1-ADAPTER]`.
3. Descarta el registro corrupto y **continúa con el siguiente**.
El contenedor mantiene su estado `healthy` y la ingesta no se detiene.

*(Insertar captura de pantalla del procesamiento exitoso)*
`![Evidencia Después - Resiliencia del Adapter](evidencias/i1/despues.png)`

```text
--- SIMULANDO OPENF1 ENVIANDO UN LOTE MIXTO ---
ERROR [I1-ADAPTER]: Registro OpenF1 inválido rechazado. Detalle: json: cannot unmarshal string into Go value of type main.Registro

✅ RESULTADO: Se procesaron 2 registros válidos y se rechazaron 1 basura.
```

## 2. Impacto en las Vistas Arquitectónicas (P4)
*   **Vista C&C (Componentes y Conectores):** Se hace explícito el componente "Adapter" dentro del Ingestor. El flujo de datos ya no es directo desde la API HTTP a la base de datos, sino que pasa por una capa de validación y aislamiento de fallos.
*   **Vista de Despliegue (Kubernetes):** El Ingestor corre con **1 sola réplica** (fijada al nodo servidor). Al tener estado en memoria (temporizadores y reloj de carrera), no puede escalarse horizontalmente sin un rediseño. Además, **no tiene sidecar de Linkerd** (Service Mesh), para evitar conflictos con el tráfico del Broker (AMQP).

---

# PARTE II: MANUAL TÉCNICO Y OPERATIVO

## 3. Archivos del Componente

| Archivo | Responsabilidad |
| --- | --- |
| `main.go` | Arma las piezas: config, conexión a Mongo y el comando (`servicio` o `descargar`) |
| `config.go` | Variables de entorno (ver abajo) |
| `openf1.go` | **[I1] Cliente de OpenF1**: reintentos con espera creciente ante 429/5xx, `Retry-After`, 404 = sin datos, y procesamiento resiliente registro por registro con `json.RawMessage`. |
| `descarga.go` | Comando `descargar`: baja la sesión y la guarda en `eventos_carrera` y `carreras`. Utiliza inserción por lotes para no saturar Mongo. |
| `normalizar.go` | Funciones puras de la descarga: cálculo de `t_carrera_ms`, parseo de vueltas, stints, ventanas de tiempo, y armado de pilotos. |
| `broker.go` | Consumidor de RabbitMQ (`ingestor.commands` e `ingestor.consultas`) y healthcheck. |
| `simulaciones.go` | Programar una simulación (una a la vez) y listar las carreras descargadas. |
| `reproduccion.go` | Monitor de simulaciones (pasa de programada a en curso) y bucle de reproducción (reloj). |
| `reloj.go` | Funciones puras del reloj de carrera, el rango de cada tick y el cálculo de la `vuelta_actual`. |

## 4. Configuración y Red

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

## 5. Módulo de Descarga (CLI)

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

## 6. Módulo de Servicio y Reproducción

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
- **Reloj**: `t = t_inicio_ms + (ahora − iniciada_en)`, avanza cada 200 ms. Los
  `eventos_carrera` no se modifican: el Motor lee los que tienen `t_carrera_ms ≤ t`. Sin
  offsets aleatorios: la misma carrera con el mismo `t_inicio_ms` da la misma secuencia (RNF-20).
- Cada segundo se actualizan en la simulación `t_carrera_ms`, `vuelta_actual` (la vuelta
  más alta empezada, la del líder), `total_vueltas` y `latido_en`. Es lo único que escribe
  la reproducción y lo leen los workers del Motor.
- Al pasar el último dato: `finalizada` con `terminada_en`. Si el Ingestor se detiene o
  se reinicia con una en curso, queda `fallida` con `motivo_fallo` (RNF-16); si Mongo
  falla más de 30 s seguidos, también.

## 7. Probar con Admin (por el Gateway, `/api/admin/`)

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

## 8. Tests

```bash
gofmt -l . && go vet ./... && go test ./...
```

Cubren el reloj (incluido el bug de `iniciada_en` reiniciada en cada tick), el rango de
cada tick, `vuelta_actual`, el cálculo de `t_carrera_ms`, los stints de la vuelta 1, los
pilotos con nulos y el rechazo de una segunda simulación. Adicionalmente, el código del Adapter (I1) fue validado con pruebas de estrés para asegurar la resiliencia ante JSON malformados.

---

# PARTE III: NOTAS PARA LA DOCUMENTACIÓN FINAL (IA)

## 9. Instrucciones para Claude (Generación del PDF)
Si eres una IA leyendo este archivo para redactar el documento de arquitectura `p4_2e.pdf`, ten en cuenta lo siguiente:

1. **Para el Escenario I1 (Puntos 1 al 6 de la rúbrica):**
   *   Usa la **Sección 1.1** para redactar la definición de la Táctica (Tailor Interface) y el Patrón (Adapter).
   *   Usa la **Sección 1.2** para el "Problema de la arquitectura actual" (mencionando la fragilidad del `json.Unmarshal` monolítico).
   *   Usa las **Secciones 1.2 y 1.3** junto con las capturas de pantalla (`antes.png` y `despues.png`) como la "Evidencia antes" y "Evidencia después".
   *   Menciona que el código fuente en `openf1.go` contiene comentarios explícitos con las etiquetas `[ARQUITECTURA - I1]` y `[EVIDENCIA - I1]` que detallan la implementación en Go.

2. **Para las Vistas Arquitectónicas (C&C y Despliegue):**
   *   Usa la **Sección 2** para explicar el cambio en la vista C&C (el Adapter ahora es un paso obligatorio de validación).
   *   En la vista de Despliegue, resalta que el Ingestor vive en Kubernetes con 1 réplica fijada al nodo servidor por su estado en memoria, y explica por qué no tiene sidecar de Linkerd (tráfico AMQP).

3. **Para las Limitaciones del Sistema:**
   *   Menciona que la falta de mTLS (por no tener Linkerd) hacia este pod se documenta como una limitación aceptada en el P4.
   *   Menciona que la arquitectura actual del Ingestor no soporta escalado horizontal (`Deployment` con > 1 réplica) por el manejo del reloj y los workers.