# PoleBet (ArquiSoft)

Plataforma de apuestas en vivo sobre carreras de F1 con **tokens simulados**
(sin dinero real). Las carreras salen del histórico de
[OpenF1](https://openf1.org) y se reproducen como si fueran en vivo.

Es una arquitectura distribuida de microservicios: API Gateway, Orquestador,
mensajería asíncrona (RabbitMQ), cuatro bases de datos y cinco lenguajes (Go,
Python, TypeScript, C# y Rust).

> **Estado.** Las historias del Prototipo 2 están implementadas y el
> **Prototipo 3** agregó los escenarios de seguridad (ver
> [Prototipo 3](#prototipo-3-escenarios-de-seguridad)). Numeración de historias:
> **HU-NN** es del Prototipo 1 y **HU2-NN** del Prototipo 2. Lo que queda del P1
> está inventariado en
> [`documentation/limpieza-prototipo-1.md`](documentation/limpieza-prototipo-1.md).

## Arquitectura (Vista C&C)

Jugadores y administrador entran **solo** por el API Gateway (el administrador,
con la CLI, por `/api/admin/`). Ningún servicio comparte base de datos con
otro: todo dato ajeno se pide por contrato (REST, WebSocket o AMQP).

| Componente        | Tipo          | Lenguaje / Stack     | Datos               |
| ----------------- | ------------- | -------------------- | ------------------- |
| **Gateway**       | Presentación/Comunicación | Nginx    | —                   |
| **Front**         | Presentación  | React + Vite, servidor Node (SSR) | —      |
| **Visor**         | Presentación  | C# Blazor WebAssembly (dentro del Front) | — |
| **CLI**           | Presentación  | Rust (ratatui)       | —                   |
| **Orquestador**   | Orquestación  | Go                   | —                   |
| **Usuarios**      | Lógica        | Python / FastAPI     | PostgreSQL Usuarios |
| **Pagos** (+ consumidor AMQP) | Lógica | Python / FastAPI  | PostgreSQL Pagos    |
| **Motor**         | Lógica        | Go                   | lee MongoDB, escribe Redis |
| **Ingestor**      | Lógica        | Go                   | escribe MongoDB     |
| **Admin**         | Lógica        | Python / FastAPI     | —                   |
| **Broker**        | Asíncrono     | RabbitMQ             | —                   |

El Motor todavía escribe en MongoDB las colecciones del mercado manual del P1
(`mercados`, `apuestas_contexto`); ver
[`services/motor/README.md`](services/motor/README.md).

La única puerta al host es el **Gateway** (443 HTTPS; el 80 solo redirige a
HTTPS). Todos los demás puertos existen solo dentro de las redes de Docker
(RNF-17).

```
services/
├── gateway/      # Nginx: única entrada (TLS, auth_request, enrutamiento, límites por IP)
├── front/        # React + Vite (SPA) y servidor Node que renderiza /mi-pagina (SSR, HU2-03)
├── visor/        # C# Blazor WASM: <visor-pista> (HU2-15), se compila dentro de la imagen del Front
├── orquestador/  # Go: registro, página SSR, billetera, calendario, inscripción, apuesta
├── usuarios/     # FastAPI: cuentas, login, cookie de sesión, identidad firmada (Ed25519)
├── pagos/        # FastAPI: billeteras, eventos, mercados, apuestas, ledger; consumidor AMQP
├── motor/        # Go: mercados estáticos y dinámicos, apuestas, fichas, liquidación, WebSocket
├── ingestor/     # Go: descarga OpenF1 y reproduce la carrera en MongoDB (HU2-16/19)
├── admin/        # FastAPI: atiende la CLI y publica órdenes y consultas en el Broker
└── cli/          # Rust: terminal del administrador (no es servicio; perfil "cli", HU2-17)
```

Cada servicio documenta su parte en `services/<nombre>/README.md`.

## Requisitos

- [Docker](https://docs.docker.com/get-docker/) con Docker Compose v2
  (`docker compose`). No hace falta instalar Go, Python, Node, .NET ni Rust en la
  máquina.

## Levantar el sistema

Desde la raíz del repositorio:

```bash
cp .env.example .env         # solo la primera vez
scripts/generar-certs.sh     # solo la primera vez: certificados TLS del Gateway
scripts/generar-llaves-identidad.sh  # solo la primera vez: llaves de la identidad firmada
scripts/generar-tokens-servicio.sh   # opcional: tokens de servicio aleatorios en el .env
docker compose up --build
```

En Windows, los mismos comandos desde **Git Bash** (los scripts son de bash).

Para desarrollo local los valores por defecto de `.env.example` ya funcionan.
Antes de un entorno compartido, cambia `JWT_SECRET`, los cuatro `TOKEN_*`
(con `scripts/generar-tokens-servicio.sh --forzar`) y `ADMIN_PASSWORD`.

Si tu `.env` es anterior al escenario 4 y todavía tiene `INTERNAL_API_TOKEN`,
corre `scripts/generar-tokens-servicio.sh`: agrega los tokens que faltan (sin
ellos el Orquestador, el Motor, Usuarios y Pagos no arrancan).

Si tu volumen de PostgreSQL Usuarios es anterior al escenario 5, recréalo
(`docker compose down -v`); si no, Usuarios no arranca. Crea las tablas con `create_all`, que no
agrega a una tabla `users` existente las columnas del bloqueo de login
(`failed_login_attempts`, `locked_until`).

El Gateway solo atiende HTTPS (escenario 1). Sus certificados no se suben al
repo: `scripts/generar-certs.sh` crea en `services/gateway/certs/` una CA local
(`ca.crt`) y el certificado del Gateway firmado por ella, válido para
`localhost`, `127.0.0.1` y `gateway`. Sin ellos Nginx no arranca. Los clientes
confían en el Gateway con `ca.crt` (`curl --cacert`, la CLI con `--ca` o
`POLEBET_CA_CERT`, o importándola en el navegador). Al Gateway solo se le montan
`polebet.crt` y `polebet.key`: la llave de la CA (`ca.key`) no entra a ningún
contenedor. Duran 365 días (`CERT_DIAS` para cambiarlo); para renovarlos,
`scripts/generar-certs.sh --forzar` y `docker compose restart gateway`.

Los servicios internos no confían en cabeceras escritas a mano (escenario 4):
Usuarios firma la identidad de cada petición con una llave privada Ed25519 y el
Orquestador y el Motor la verifican con la pública.
`scripts/generar-llaves-identidad.sh` crea el par en `services/usuarios/llaves/`
(tampoco se sube al repo). La privada solo se monta en Usuarios. Sin las llaves,
Usuarios, el Orquestador y el Motor no arrancan.

Cuando el stack esté arriba, todo entra por el Gateway:

- **Jugadores:** https://localhost/
  (`curl --cacert services/gateway/certs/ca.crt https://localhost/health`)
- **Admin (CLI del administrador):** https://localhost/api/admin/health. La CLI
  se abre con `docker compose run --rm cli` (ver
  [`services/cli/README.md`](services/cli/README.md)).

Comprobar que los 14 contenedores están sanos:

```bash
docker compose ps
```

Detener y limpiar:

```bash
docker compose down          # detiene los contenedores
docker compose down -v       # además borra los volúmenes de datos (BD)
```

> Si cambias el esquema de alguna base o los scripts de `db/`, recrea los
> volúmenes con `docker compose down -v` antes de volver a levantar.

### CLI del administrador (HU2-17)

Con el stack arriba, la terminal del administrador se abre con:

```bash
docker compose run --rm cli    # entra con ADMIN_EMAIL / ADMIN_PASSWORD del .env
```

No cuenta entre los 14 contenedores (perfil `cli`). Entra por HTTPS al Gateway
(`https://gateway/api/admin`). Teclas, paneles y cómo correrla con Rust
instalado: [`services/cli/README.md`](services/cli/README.md).

## Contenedores

| Contenedor        | Qué es                                        | Historias principales |
| ----------------- | --------------------------------------------- | --------------------- |
| `gateway`         | Nginx, única entrada (80/443)                 | T2-01, escenarios 1, 2, 4 y 5 |
| `front`           | SPA + SSR de `/mi-pagina`, incluye el visor   | HU2-03, HU2-05, HU2-15 |
| `orquestador`     | Coordina los flujos del jugador               | T2-02, HU2-01/03/04/05/06/09 |
| `usuarios`        | Cuentas, sesión, admin inicial, identidad firmada | HU2-01/02, escenarios 4 y 5 |
| `pagos`           | Billeteras, eventos, mercados, apuestas, ledger | HU2-04/06/07/10/12 |
| `pagos-consumer`  | Responde por AMQP las consultas del administrador | HU2-20/21/22 |
| `motor`           | Mercados, apuestas, fichas, liquidación, WebSocket | HU2-07/08/09/10/11/13/14 |
| `ingestor`        | Descarga OpenF1 y reproduce la carrera        | HU2-16/19 |
| `admin`           | Backend de la CLI, publica en el Broker       | HU2-17/18/19/23 |
| `postgres-usuarios`, `postgres-pagos`, `mongo`, `redis`, `rabbitmq` | Infraestructura (imágenes oficiales) | — |

La CLI (`cli`, perfil `cli`) es un cliente y no cuenta entre los 14.

## Redes y propiedad de los datos (RNF-18, escenario 3)

Cada red reúne solo a quienes deben hablar entre sí; Docker aísla redes
distintas, así que la membresía funciona como regla de filtrado. Todas son
`internal` (sin Internet) salvo `borde` e `ingestor_salida`.

| Red               | Contenedores                                   |
| ----------------- | ---------------------------------------------- |
| `borde`           | gateway, front, cli                            |
| `gw_backend`      | gateway → usuarios, orquestador, motor         |
| `gw_admin`        | gateway → admin                                |
| `orq_backend`     | orquestador → usuarios, pagos, motor           |
| `motor_pagos`     | motor → pagos                                  |
| `admin_usuarios`  | admin → usuarios                               |
| `broker`          | rabbitmq, admin, pagos-consumer, ingestor      |
| `datos_usuarios`  | postgres-usuarios, usuarios                    |
| `datos_pagos`     | postgres-pagos, pagos, pagos-consumer          |
| `datos_mongo`     | mongo, ingestor (escribe), motor (lee)         |
| `datos_redis`     | redis, motor                                   |
| `ingestor_salida` | ingestor (única salida a Internet, para OpenF1) |

Así el Motor no puede siquiera resolver el DNS de la base de Pagos, y viceversa.

## Configuración

Todo se configura en `.env` (copiado de `.env.example`). Variables clave:

| Variable                                   | Descripción                                    |
| ------------------------------------------ | ---------------------------------------------- |
| `USUARIOS_DB_*`                            | Credenciales de la PostgreSQL de Usuarios      |
| `PAGOS_DB_*`                               | Credenciales de la PostgreSQL de Pagos         |
| `MONGO_*`                                  | Credenciales de MongoDB                        |
| `RABBITMQ_*`                               | Credenciales del Broker                        |
| `OPENF1_API_KEY`                           | Opcional; el histórico de OpenF1 es gratis sin token (solo Ingestor) |
| `ALLOWED_ORIGINS`                          | Orígenes aceptados por el WebSocket del Motor  |
| `JWT_SECRET` / `JWT_EXPIRE_MINUTES`        | Firma y duración de la cookie de sesión (solo los tiene Usuarios) |
| `TOKEN_ORQUESTADOR_USUARIOS`, `TOKEN_ORQUESTADOR_PAGOS`, `TOKEN_ORQUESTADOR_MOTOR`, `TOKEN_MOTOR_PAGOS` | Tokens de servicio para `/internal/*`, uno por par llamador → destino (mín. 32 caracteres, distintos entre sí; escenario 4) |
| `COP_PER_TOKEN`                            | Tasa fija COP → token (RF-05)                  |
| `ADMIN_EMAIL` / `ADMIN_PASSWORD` / `ADMIN_NAME` | Administrador inicial; Usuarios lo crea al arrancar |
| `BETTING_WINDOW_SECONDS` / `OBSERVATION_WINDOW_SECONDS` | Ventanas de apuesta y de observación de los mercados dinámicos y del mercado manual del P1 (RF-10/13, RNF-19) |

`EVENT_INITIAL_CHIPS`, `EVENT_COMMISSION_PCT` y `EVENT_MIN_WAGER_PCT` no están
en `.env.example`: Pagos y el Motor usan sus valores por defecto (1000, 10 y 50).
Compose solo se los pasa al Motor, así que si los defines en `.env` los dos
servicios quedan con valores distintos.

## Prototipo 3: escenarios de seguridad

| Escenario | Qué agrega | Dónde está documentado |
| --------- | ---------- | ---------------------- |
| 1. Canal seguro | Gateway solo por HTTPS con CA local; la CLI confía en `ca.crt` | [`services/gateway/README.md`](services/gateway/README.md) |
| 2. Reverse proxy | Admin sin puerto propio, detrás del Gateway en `/api/admin/` | [`documentation/prototipo3/escenario-2-reverse-proxy/`](documentation/prototipo3/escenario-2-reverse-proxy/README.md) |
| 3. Segmentación de red | Una red por relación «quién habla con quién» | [`documentation/prototipo3/escenario-3-segmentacion/`](documentation/prototipo3/escenario-3-segmentacion/README.md) |
| 4. Autenticación entre servicios | Identidad firmada (Ed25519) y un token por par de servicios | [`documentation/prototipo3/escenario-4-auth-servicios/`](documentation/prototipo3/escenario-4-auth-servicios/README.md) |
| 5. Rate limiting | Límites por IP en el Gateway y bloqueo progresivo del login en Usuarios | [`services/gateway/README.md`](services/gateway/README.md), [`services/usuarios/README.md`](services/usuarios/README.md); resultados de carga en [`resultados/`](resultados/) |

Las pruebas de carga del escenario 5 son scripts de [k6](https://k6.io) en
`scripts/` (`performance_*.js`, `api_niveles.js`, `ws_niveles.js`,
`fuerza_bruta.js`, `carga_*.js`). `scripts/correr_niveles.sh` y
`scripts/correr_niveles_api_ws.sh` los corren nivel por nivel y dejan un JSON por
nivel en `resultados/`. El análisis está en
`resultados/PoleBet_Escenario5_Analisis_Metricas.pdf`.

## Datos del prototipo 1 (T2-03)

Usuarios y Pagos crean sus tablas al arrancar, vacías. Para traer las cuentas y
los saldos del P1, con el stack actual arriba:

```bash
scripts/migrar-p1.sh   # P1_DB_NAME=<POSTGRES_DB del .env del P1> si no era apuestas_db
```

Copia `users` (sin `balance` ni `points`) a PostgreSQL Usuarios y cada saldo a
`wallets` en PostgreSQL Pagos, y falla si los totales no coinciden. El historial
de apuestas del P1 no se migra. Detalle en el encabezado del script.

## Documentación

Índice completo en [`documentation/README.md`](documentation/README.md). Lo más
consultado:

- Modelo de datos: [`documentation/modelo-datos-p2.pdf`](documentation/modelo-datos-p2.pdf)
- Contrato del Orquestador: [`documentation/orquestador-api.md`](documentation/orquestador-api.md)
- Una ficha por historia del P2: `documentation/hu2-*.md`
- Escenarios del P3: [`documentation/prototipo3/`](documentation/prototipo3/)
- Material histórico del P1: [`documentation/p1/`](documentation/p1/README.md)
