# Usuarios (HU2-01, HU2-02)

Servicio **Usuarios** (Python / FastAPI). Dueño: **Misael**. Es el dueño de la
PostgreSQL **Usuarios** (tabla `users`) y el único que emite el JWT de sesión.

## Rutas

| Ruta | Quién la llama | Qué hace |
| --- | --- | --- |
| `POST /auth/login` | Front, vía Gateway (`/api/auth/login`); Admin (RF-21) | Valida correo y contraseña y deja el JWT en la cookie `session` (HttpOnly, SameSite=Lax, Secure con `SESSION_COOKIE_SECURE=true`). 200 `{id, nombre, email, rol}` · 401 «Correo o contraseña incorrectos» · 429 con `Retry-After` si la cuenta está bloqueada |
| `POST /auth/logout` | Front, vía Gateway | Borra la cookie. Siempre 204 |
| `GET /auth/me` | Front, vía Gateway | El usuario de la cookie, o 401. El front lo usa al recargar |
| `GET /internal/auth` | Gateway (`auth_request`); Admin | 204 + `X-User-Id`, `X-User-Rol` y `X-User-Token` (identidad firmada, escenario 4) si la cookie es válida; 401 si no |
| `POST /internal/users` | Orquestador (registro, HU2-01) | Crea el jugador con el `id` que manda el Orquestador. 201 · 200 si ese `id` ya existía con el mismo correo · 409 correo repetido · 422 datos inválidos |
| `GET /internal/users/{id}` | Orquestador (página SSR, HU2-03) | `{id, nombre, email, rol}` o 404 |
| `GET /health` | Docker | 200, o 503 si PostgreSQL no responde |

Las rutas `/internal/users*` exigen `X-Internal-Service-Token` con el token
del Orquestador (`TOKEN_DESDE_ORQUESTADOR`, escenario 4): el Motor y Pagos no
lo tienen y reciben 401. `POST
/internal/users` acepta `Idempotency-Key: user:{id}` para que el cliente del
Orquestador pueda reintentarla; si llega otra clave, 400.

`GET /internal/auth` no pide token: la llama Nginx, que no lee el `.env`, y
Usuarios no está publicado al host, así que solo el Gateway la alcanza.

## Decisiones

- **JWT igual al del prototipo 1:** HS256 con `JWT_SECRET`, claims `sub`
  (uuid), `rol` (`player` | `admin`) y `exp`, en la cookie `session`. Solo
  Usuarios tiene `JWT_SECRET` (escenario 4).
- **Identidad firmada (escenario 4):** en cada `/internal/auth`, un JWT EdDSA
  (Ed25519) de 60 s con `sub`, `rol`, `iss=usuarios` y `aud=polebet`, firmado con
  la llave privada (`IDENTIDAD_LLAVE_PRIVADA`, de
  `scripts/generar-llaves-identidad.sh`). El Orquestador y el Motor lo verifican
  con la pública. Ver `app/core/identidad.py`.
- **El rol sale de la base, no del token**, en `/internal/auth` y `/auth/me`:
  un usuario borrado pierde la sesión y un token alterado no sube de rol.
- **Mensaje único** para cualquier credencial inválida, y un hash señuelo para
  que un correo inexistente tarde lo mismo que una clave mala (no se puede
  averiguar qué correos existen).
- **Bloqueo progresivo del login** (táctica «Restrict login», complementa el
  rate limiting del Gateway del escenario 5): los primeros 3 fallos seguidos de
  una cuenta responden 401; desde el 4.º la cuenta queda bloqueada 30 s, luego
  120 s y después 300 s por cada fallo nuevo (tope). Mientras está bloqueada,
  `/auth/login` responde 429 con `Retry-After`, aunque la contraseña sea
  correcta. Un login correcto pone el contador en 0. Se cuenta por cuenta, no por
  IP; un correo inexistente no se bloquea. Columnas `failed_login_attempts` y
  `locked_until` de `users`; constantes en `app/services/auth.py`. El login toma
  la fila con `SELECT ... FOR UPDATE`, así que los intentos simultáneos a la
  misma cuenta se atienden de a uno y una ráfaga en paralelo no se salta el
  bloqueo.
- **Contraseñas en bcrypt**, nunca en texto plano (RNF-06).
- **Correo case-insensitive:** se guarda en minúsculas (`normalizar_email`).
- **Cookie `Secure`:** en el compose `SESSION_COOKIE_SECURE=true`, porque el
  Gateway solo sirve HTTPS (escenario 1). El valor por defecto en `config.py`
  es `false`, para correr el servicio suelto sin TLS.
- **Login detrás de una interfaz** (`ProveedorIdentidad`), para pasar a OAuth
  sin tocar los routers.
- **Administrador inicial (RF-21):** con la separación de bases la tabla
  `users` pasó de Pagos a Usuarios, y con ella la creación del admin. Si
  `ADMIN_EMAIL` y `ADMIN_PASSWORD` están definidos, Usuarios lo crea al
  arrancar; si ya existe no lo toca, y si ese correo es de un jugador no
  arranca.

## Estructura

```
app/main.py                      # arranque (lee la llave, espera a la BD, crea tablas y admin), routers y /health
app/config.py                    # variables de entorno (JWT_SECRET, TOKEN_DESDE_ORQUESTADOR e IDENTIDAD_LLAVE_PRIVADA obligatorias)
app/db.py                        # conexión a PostgreSQL y create_all
app/models.py                    # tabla users (incluye failed_login_attempts y locked_until)
app/schemas/usuarios.py          # cuerpos de entrada y el objeto usuario {id, nombre, email, rol}
app/core/security.py             # bcrypt y JWT de la cookie
app/core/identidad.py            # identidad firmada (Ed25519) para Orquestador y Motor
app/core/session.py              # cookie de sesión
app/core/internal_auth.py        # token de servicio
app/deps.py                      # sesión de BD, token de servicio, usuario de la cookie
app/routers/auth.py              # /auth/*
app/routers/internal.py          # /internal/*
app/services/auth.py             # login (ProveedorIdentidad) y bloqueo progresivo
app/services/usuarios.py         # crear y leer cuentas (registro idempotente)
app/services/admin_bootstrap.py  # administrador inicial
llaves/                          # identidad.key e identidad.pub (scripts/generar-llaves-identidad.sh, en .gitignore)
```

La llave privada llega al contenedor como secret de Compose
(`/run/secrets/identidad_llave_privada`); la pública la montan el Orquestador y
el Motor. Sin la llave privada Usuarios no arranca.

Al arrancar, `init_db` (`app/db.py`) crea las tablas que faltan con
`create_all` y agrega las columnas listadas en `COLUMNAS_AGREGADAS` con
`ADD COLUMN IF NOT EXISTS`, porque `create_all` no altera tablas existentes. Así
una base creada antes del bloqueo progresivo se completa sola. Al agregar una
columna a un modelo existente, súmala a esa lista.

## Pruebas

Contra una PostgreSQL aparte (como en `services/pagos/README.md`):

```bash
pip install -r requirements-dev.txt
DATABASE_URL=postgresql+psycopg://arqui:arqui_pass@localhost:55432/usuarios_db pytest
```

Sin PostgreSQL, las pruebas se saltan (skip). `tests/conftest.py` pone valores
de prueba para `JWT_SECRET`, `TOKEN_DESDE_ORQUESTADOR` y el admin, y genera una
llave Ed25519 temporal: no hace falta el `.env` ni `llaves/`.

## Puerto

Interno **8001** (así lo espera `USUARIOS_BASE_URL` en el contrato). No se publica al host.
