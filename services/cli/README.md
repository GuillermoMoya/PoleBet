# CLI del administrador (Rust) — HU2-17

Interfaz de terminal al estilo lazydocker para el administrador de PoleBet. Habla **solo
con Admin**, siempre **a través del API Gateway por HTTPS** (`/api/admin`, escenario 2 del
P3): nunca con Pagos, el Ingestor ni OpenF1. No es un servicio del
stack sino el cliente del administrador (componente de presentación, RNF-02).

```
 PoleBet  CLI del administrador                     Administrador · admin@arqui.local · https://gateway/api/admin
╭ Paneles ─────────────────╮╭ Rentabilidad ───────────────────────────────────────────────────────────╮
│  1 Simulación            ││ Filtros activos: Tipo=dinamica                                          │
│  2 Resumen financiero    ││ No aplican a esta consulta: Modo                                        │
│▸ 3 Rentabilidad ⠹        ││ ⠹ Consultando… 2 s                                                      │
│  4 Horarios              ││ Puedes seguir navegando mientras llega la respuesta.                    │
│  5 Participación         ││                                                                         │
╰──────────────────────────╯│                                                                         │
╭ Filtros ─────────────────╮│                                                                         │
│Tipo de apuesta: dinamica ││                                                                         │
│Modo: torneo              ││                                                                         │
╰──────────────────────────╯╰─────────────────────────────────────────────────────────────────────────╯
 ↑↓ panel   → entrar   1-5 ir a   r recargar   f filtros   c limpiar   s cerrar sesión   q salir
```

## Correr

Antes, una sola vez: los certificados del Gateway (CA local + certificado firmado por ella).
En Windows, desde Git Bash:

```bash
scripts/generar-certs.sh --forzar && docker compose restart gateway
```

### En Docker

Con el stack levantado (`docker compose up -d`), desde la raíz del repo (igual en bash y
PowerShell):

```bash
docker compose run --rm cli
```

El servicio `cli` tiene el perfil `cli`, así que `docker compose up` no lo levanta y siguen
siendo 14 contenedores. Va en la red `borde`, como cualquier cliente externo, y entra por
`https://gateway/api/admin`. El compose le monta **solo** `services/gateway/certs/ca.crt` en
`/certs/ca.crt` (`POLEBET_CA_CERT=/certs/ca.crt`); si no existe, `docker compose run` falla
en vez de crear una carpeta.

### Desde el host

Con Rust instalado (1.87 o superior):

```bash
cd services/cli
cargo run --release -- --ca ../gateway/certs/ca.crt          # Admin en https://localhost/api/admin
POLEBET_CA_CERT=../gateway/certs/ca.crt cargo run --release  # lo mismo, con la variable
cargo run --release -- --url https://otra-maquina/api/admin --ca ruta/a/ca.crt
```
```powershell
cd services\cli
cargo run --release -- --ca ..\gateway\certs\ca.crt
$env:POLEBET_CA_CERT = "..\gateway\certs\ca.crt"; cargo run --release
```

Sin Rust, con la imagen ya construida (`docker compose build cli`) y la red del host (en
Docker Desktop, `--network host` hay que activarlo en la configuración):

```bash
docker run --rm -it --network host -v "$PWD/services/gateway/certs/ca.crt:/certs/ca.crt:ro" \
  -e POLEBET_ADMIN_URL=https://localhost/api/admin arquisoft-prototipo2-cli
```
```powershell
docker run --rm -it --network host -v "${PWD}\services\gateway\certs\ca.crt:/certs/ca.crt:ro" `
  -e POLEBET_ADMIN_URL=https://localhost/api/admin arquisoft-prototipo2-cli
```

La URL sale de `--url`, de `POLEBET_ADMIN_URL` o, si no hay ninguna, de
`https://localhost/api/admin`. La CA, de `--ca` o `POLEBET_CA_CERT`.

### HTTPS (T3-06)

La CLI habla HTTP o HTTPS según la URL, con TLS de `rustls` (Rust puro: la imagen no
lleva OpenSSL). Con HTTPS **siempre verifica el certificado**; no hay opción para
apagarlo. Confía en las CA públicas y, además, en la que se le pase con `--ca` o
`POLEBET_CA_CERT`. El Gateway usa la CA local de `scripts/generar-certs.sh`, así que
para hablar con él hay que pasarle `services/gateway/certs/ca.crt` (la CA, no
`polebet.crt` ni ninguna llave).

Si el certificado no se acepta, la CLI dice por qué en la pantalla de login:

| Mensaje | Qué hacer |
| --- | --- |
| «… no es de una CA de confianza» | Pasar la CA con `--ca` o `POLEBET_CA_CERT` |
| «… no vale para ese nombre» | Usar `localhost` (desde el host) o `gateway` (dentro de Docker) |
| «… está vencido» | `scripts/generar-certs.sh --forzar` y `docker compose restart gateway` |

Una CA que no existe o no es un PEM con certificados se avisa antes de abrir la
interfaz.

Para entrar se usa una cuenta con rol `admin`. La inicial es `ADMIN_EMAIL` /
`ADMIN_PASSWORD` del `.env`.

## Teclas

| Tecla | Qué hace |
| --- | --- |
| `↑` `↓` (o `k` `j`) | En el menú: cambia de panel. En el contenido: mueve la fila (`PgUp` `PgDn` de a 10) |
| `1`–`5` | Va directo a un panel |
| `→` `Enter` `Tab` (o `l`) | Pasa del menú al contenido |
| `←` `Esc` (o `h`) | Vuelve al menú |
| `Enter` / `p` (en Simulación) | Programa la carrera seleccionada |
| `r` | Repite la consulta del panel |
| `f` | Edita los filtros · `c` los limpia |
| `s` | Cierra la sesión |
| `q` / `Ctrl+C` | Sale |

## Paneles

| Panel | Historia | Ruta de Admin |
| --- | --- | --- |
| Simulación | HU2-19 | `GET /carreras` y `POST /simulacion` |
| Resumen financiero | HU2-20 | `POST /consultas` `resumen_financiero` |
| Rentabilidad | HU2-21 | `POST /consultas` `rentabilidad` |
| Horarios | HU2-22 | `POST /consultas` `horarios` |
| Participación | HU2-22 | `POST /consultas` `participacion` |

**Filtros (HU2-23):** evento, desde, hasta, tipo de apuesta, modo, plantilla y top N. La
CLI manda todos los que estén puestos y muestra lo que Admin respondió: cuáles aplicó
(`filtros_aplicados`) y cuáles no aplican a esa consulta (`filtros_no_aplicados`). El id de
un evento se ve en el panel Participación.

## Cómo cumple HU2-17

- **Solo entra el rol admin (RF-21).** `POST /login` de Admin valida contra Usuarios. Con
  rol jugador, Admin responde 403 y la CLI muestra «Solo los administradores pueden usar la
  CLI». Si el token vence (401), la CLI vuelve sola al login.
- **Ninguna opción toca dinero ni apuestas.** La CLI solo consulta, lista carreras y programa
  simulaciones.
- **Panel de simulación.** Muestra las carreras descargadas en MongoDB (las da el
  Ingestor). `Enter` abre un cuadro con los minutos de anticipación (10 por defecto, de 1 a
  120). Los errores de Admin se muestran ahí mismo, por ejemplo el 409 «Ya hay una
  simulación programada o en curso».
- **«Consultando…» sin bloquear (RF-30).** Cada petición corre en una tarea de tokio. El
  panel muestra el indicador y los segundos que lleva, y el administrador puede cambiar de
  panel o lanzar otra consulta mientras tanto. Cada petición lleva un id: si llega una
  respuesta vieja (porque el panel se recargó o cambiaron los filtros), se descarta. Admin
  corta a los 10 s con «La consulta tardó demasiado»; si ni eso llega, la CLI se rinde a
  los 12 s con el mismo aviso.

## Estructura

```
src/main.rs       arranque (--url, --ca), terminal y bucle (dibujar → tecla → respuestas)
src/lib.rs        declara los módulos (los usan main.rs y tests/)
src/app.rs        estado y teclas; devuelve las peticiones y recibe las respuestas (sin red ni terminal)
src/ejecutor.rs   corre cada petición contra Admin
src/api.rs        cliente REST de Admin y traducción de errores (401, 403, 504, 422…)
src/modelos.rs    respuestas de Admin en JSON
src/ui.rs         dibujo con ratatui
src/formato.rs    miles con punto y horas de Colombia
tests/en_vivo.rs  recorrido contra un Admin real (se salta por defecto)
tests/certs/      CA y certificado para localhost, solo para las pruebas de HTTPS
```

## Pruebas

```bash
cd services/cli
cargo fmt --check && cargo clippy --all-targets && cargo test
```

Las pruebas no necesitan el stack: la lógica de `app.rs` se prueba con teclas y respuestas
falsas, y `ui.rs` se dibuja en una terminal en memoria (`TestBackend`). Las de HTTPS
(`api.rs`) levantan un servidor TLS local con `tests/certs/` y comprueban que con la CA
la CLI conecta, que sin ella o con un nombre que no está en el certificado se rechaza, y
que una CA inválida no deja crear el cliente.

Con el stack arriba, `tests/en_vivo.rs` entra con el admin, recorre los cinco paneles e
imprime cada pantalla. También comprueba que un jugador no entra:

```bash
POLEBET_CA_CERT=../gateway/certs/ca.crt \
POLEBET_ADMIN_PASSWORD=... POLEBET_JUGADOR_EMAIL=... POLEBET_JUGADOR_PASSWORD=... \
  cargo test --test en_vivo -- --ignored --nocapture
```

Va contra `https://localhost/api/admin` (otra URL con `POLEBET_ADMIN_URL`).

Sin Rust instalado, lo mismo con Docker (`target/` queda dentro del contenedor; añade
`--network host` para la prueba en vivo):

```bash
docker run --rm -v "$PWD":/app -w /app -e CARGO_TARGET_DIR=/tmp/target rust:1-slim-bookworm cargo test --locked
```
```powershell
docker run --rm -v "${PWD}:/app" -w /app -e CARGO_TARGET_DIR=/tmp/target rust:1-slim-bookworm cargo test --locked
```

(En Linux con SELinux, como Fedora, monta con `"$PWD":/app:z`.)
