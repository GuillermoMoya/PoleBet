# Front de PoleBet (React + Vite + TypeScript)

Capa de presentación: una SPA de React y un servidor Node (`server/servidor.mjs`) que la sirve y arma `/mi-pagina` con SSR (HU2-03). No sabe de dónde vienen los datos: el navegador solo habla con el API Gateway (`/api/...` por REST y `/api/ws` por WebSocket), y el servidor Node también.

## Estructura

```
index.html
vite.config.ts            # proxy de desarrollo, los dos builds (SPA y SSR) y configuración de Vitest
server/servidor.mjs       # servidor Node del contenedor: SPA, /mi-pagina con SSR (HU2-03) y archivos del visor
Dockerfile                # build de la SPA y del SSR, publica el visor con .NET y arma la imagen Node
src/
  main.tsx                # proveedores: router, sesión y WebSocket
  App.tsx                 # rutas
  estilos/tokens.css      # paleta, tipografía y medidas (variables CSS)
  estilos/base.css        # clases compartidas: .tarjeta, .boton, .etiqueta...
  api/config.ts           # URLs base: /api (Gateway) y las del P1 (/api/pagos, /api/motor)
  api/http.ts             # wrapper de fetch (cookie, 401, 403, 429, errores)
  api/ws.ts               # cliente WebSocket con reconexión
  api/WsContexto.tsx      # una sola conexión para toda la app: useWs()
  api/tipos.ts            # tipos de mensajes y respuestas
  auth/AuthContext.tsx    # sesión: useAuth() (HU2-02, contra Usuarios por el Gateway)
  auth/api.ts             # /api/auth/login, /api/auth/logout, /api/auth/me (Usuarios) y /api/registro (Orquestador)
  auth/destino.ts         # a dónde ir después del login según el rol
  auth/RutaProtegida.tsx  # protege rutas por sesión y rol
  billetera/              # HU2-04: saldo y compra de tokens; contexto del saldo que usa el header
  componentes/            # Layout (header) y Pendiente (avisos de «no encontrada» y «acceso denegado»)
  paginas/                # una pantalla por ruta
  posiciones/             # HU-05 / HU2-14: posiciones en vivo
  eventos/                # HU2-05/06/07/09: calendario, inscripción al torneo y apuesta estática
  dinamicas/              # HU2-08: apuesta dinámica en vivo en /carrera
  torneo/                 # HU2-11: ranking del torneo en /carrera
  visor/                  # HU2-15: tarjeta del visor de pista (<visor-pista>, Blazor) y "Siguiendo"
  ssr/                    # HU2-03: página del usuario y sus entradas de servidor y de hidratación
  mercados/               # P1 heredado (HU-11): mercado manual del admin y su estado en /carrera
  apuestas/               # P1 heredado (HU-06): apostar en el mercado manual (JavaScript)
```

`mercados/`, `apuestas/` y `paginas/Admin.tsx` son el flujo del mercado manual del P1. Siguen montados en `/carrera` y `/admin`, pero su continuidad está pendiente de decisión (`documentation/limpieza-prototipo-1.md`, §1 y §4). Su documentación está en `documentation/p1/`.

## Rutas

| Ruta | Pantalla | Historia | Quién entra |
| --- | --- | --- | --- |
| `/registro` | Registro | HU2-01 | todos |
| `/login` | Inicio de sesión | HU2-02 | todos |
| `/carrera` | Posiciones, visor, apuesta en vivo y ranking; también el mercado manual del P1 | HU2-14, HU2-15, HU2-08, HU2-11; P1: HU-06, HU-08, HU-11 | jugador |
| `/eventos` | Calendario, mercados estáticos e inscripción al torneo | HU2-05, HU2-06, HU2-07, HU2-09 | jugador |
| `/billetera` | Saldo y compra de tokens | HU-03, HU2-04 | jugador |
| `/mi-pagina` | Página del usuario (SSR, la sirve el servidor Node, no React Router) | HU2-03 | jugador |
| `/admin` | Abrir mercados manuales (P1 heredado, fuera del `Layout`) | HU-11, HU-12 | admin |
| `/estado` | Diagnóstico de backends y WebSocket | HU-10 | todos |

Si agregas una pantalla nueva, créala en `src/paginas/`, regístrala en `App.tsx` y, si va en el menú, en `ENLACES` de `componentes/Layout.tsx`; el header y el estilo ya vienen del `Layout`.

## Correr

La forma completa es con el sistema entero: `docker compose up --build` desde la raíz del repo y abrir https://localhost (el Gateway; el puerto 80 redirige a HTTPS). El contenedor `front` no publica puertos: solo lo alcanza el Gateway.

Para desarrollar solo el front necesitas Node 20 o superior.

```bash
cd services/front
npm install
npm run dev        # http://localhost:5173
```

Sin Node instalado, lo mismo con Docker:

```bash
docker run --rm -it --network host -u $(id -u):$(id -g) -e HOME=/tmp \
  -v "$PWD":/app -w /app node:22-alpine sh -c "npm install && npm run dev"
```

| Comando | Qué hace |
| --- | --- |
| `npm run dev` | Servidor de desarrollo de Vite con proxy (ver abajo) |
| `npm test` | Vitest (`src/**/*.test.ts(x)`) |
| `npm run typecheck` | Solo revisa los tipos |
| `npm run build` | Revisa los tipos y compila la SPA a `dist/` y el SSR a `dist-ssr/` |
| `npm start` | Servidor Node (`server/servidor.mjs`) sobre `dist/` y `dist-ssr/` |
| `npm run preview` | `vite preview` de `dist/` (sin SSR) |

## Cómo se conecta con los backends

El front llama a `/api/...` en su mismo origen. En Docker ese origen es el Gateway, que enruta (`services/gateway/rutas.conf`):

| Prefijo | Destino |
| --- | --- |
| `/api/auth/` | Usuarios (login, logout, `me`) |
| `/api/registro` | Orquestador (público) |
| `/api/ws` | Motor (WebSocket del Difusor, valida la sesión) |
| `/api/admin/` | Admin (lo usa la CLI, no el front) |
| `/api/` (resto) | Orquestador, sin el prefijo `/api`, con la sesión validada |
| `/` | Front (servidor Node, puerto interno 3000) |

Como todo es del mismo origen, la cookie de sesión viaja sola, también al abrir el WebSocket. Pagos, Motor y los demás servicios no se publican al host.

En desarrollo, el proxy de Vite (`vite.config.ts`) reenvía `/api` al Gateway (`PROXY_GATEWAY`, por defecto `http://localhost:80`). Además tiene dos reglas del P1, `/api/pagos` → `localhost:8000` y `/api/motor` → `localhost:8080` quitando el prefijo, que hoy no llevan a ningún lado porque docker compose ya no publica esos puertos. Ver «Problemas abiertos».

```ts
// Las rutas son de ejemplo.
import { http } from "../api/http";

const saldo = await http.get<Billetera>("api", "/billetera");                       // GET  /api/billetera
const compra = await http.post<Compra>("api", "/billetera/compras", { monto_cop }); // POST con cuerpo JSON
```

`http` siempre envía la cookie y, si algo falla, lanza un `ErrorHttp` con `status`, `message` en español y, si el Orquestador lo manda, `codigo` (`status` 0 = no hubo respuesta). Un 401 cierra la sesión, lo que lleva a `/login`; un 403 muestra un aviso de acceso denegado; un 429 trae `reintentarEnSegundos` (de `Retry-After`).

## Variables de entorno

Opcionales. Copia `.env.example` a `.env` dentro de `services/front/` para cambiarlas. `docker-compose.yml` no define ninguna `VITE_*`: la imagen usa los valores por defecto.

| Variable | Por defecto | Para qué |
| --- | --- | --- |
| `VITE_SHOW_LATENCY` | `false` | `true` muestra la latencia en `/carrera` y los fps del visor |
| `VITE_MOTOR_WS_URL` | mismo origen (`/api/ws`) | URL WebSocket del motor, sin `/ws` |
| `VITE_PAGOS_URL` | `/api/pagos` | Base de `http(..."pagos"...)` (P1, solo `/estado`) |
| `VITE_MOTOR_URL` | `/api/motor` | Base de `http(..."motor"...)` (P1: mercado manual, `/estado`) |

Solo para el servidor de desarrollo: `PROXY_GATEWAY`, `PROXY_PAGOS` y `PROXY_MOTOR` cambian a dónde reenvía el proxy.

Para el servidor Node (`npm start` y el contenedor): `PORT` (por defecto 3000) y `GATEWAY_URL`, la dirección del Gateway desde el servidor. En compose es `http://gateway:8080`, el puerto HTTP interno del Gateway.

## Sesión (HU2-02)

El login es contra Usuarios, a través del Gateway. El JWT vive en una cookie `HttpOnly` que JavaScript **no puede leer**; el navegador la envía sola en cada petición (`credentials: "include"`), también al abrir el WebSocket, y el Gateway la valida en cada ruta protegida.

| Momento | Qué pasa |
| --- | --- |
| Carga la app | `GET /api/auth/me`. Mientras responde, `cargando` es `true` y las rutas protegidas esperan (recargar no saca al usuario) |
| `/login` | `iniciarSesion(email, password)` → `POST /api/auth/login`. Un 401 muestra «Correo o contraseña incorrectos» |
| `/registro` | `POST /api/registro` (Orquestador: cuenta en Usuarios y billetera en Pagos) y luego el login con los mismos datos |
| Botón Salir | `cerrarSesion()` → `POST /api/auth/logout` y vuelve a `/login` (limpia el front aunque Usuarios no responda) |
| Cualquier 401 | `http.ts` avisa y la sesión se limpia; `RutaProtegida` lleva a `/login` |

```tsx
const { usuario, cargando, iniciarSesion, cerrarSesion } = useAuth();
// usuario: { id, nombre, email, rol: "player" | "admin" } | null
```

Para probar a mano, los jugadores se crean desde `/registro`. El admin lo crea Usuarios al arrancar con `ADMIN_EMAIL`, `ADMIN_PASSWORD` y `ADMIN_NAME` del `.env` de la raíz; al entrar con él, el front lo lleva a `/admin`.

## WebSocket

Hay una sola conexión para toda la app. Se abre al iniciar sesión y, si se cae, se reconecta sola con espera de 1, 2, 4, 8 y luego 10 segundos.

```tsx
const { estado, suscribir } = useWs(); // estado: conectando | abierta | reconectando | cerrada

useEffect(() => suscribir<MiPayload>(TIPOS_WS.mercadoAbierto, (payload) => { /* ... */ }), [suscribir]);
```

`suscribir` devuelve la función para desuscribirse, por eso se puede retornar directo desde el `useEffect`. Los mensajes llegan con el sobre del motor, `{ "type": "...", "payload": { ... } }`, y los tipos están en `TIPOS_WS` (`api/tipos.ts`), con los mismos nombres de `services/motor/internal/ws/mensajes.go`.

## Posiciones en vivo (HU-05 / HU2-14)

`/carrera` pide primero `GET /api/posiciones` (el Orquestador lee la foto del Motor) y luego escucha el mensaje `posiciones`. Cuando el WebSocket vuelve de una caída, pide la foto otra vez. Mientras no hay conexión se ve el aviso «Reconectando…», y la fila de un piloto que cambia de puesto se resalta un momento.

Formato de la foto (respuesta del `GET` y `payload` del mensaje; el tipo es `FotoPosiciones` en `api/tipos.ts`):

```json
{
  "carrera_id": "2026_costa_azul",
  "vuelta": 18,
  "total_vueltas": 57,
  "actualizado_en": "2026-10-04T18:30:00.000Z",
  "emitido_en": "2026-10-04T18:30:00.120Z",
  "pilotos": [
    { "posicion": 1, "numero": 4, "codigo": "VAR", "nombre": "L. Varga", "equipo": "Scuderia Roja", "color_equipo": "#E10600", "diferencia": "Líder" }
  ]
}
```

`emitido_en` es el momento en que el motor envía el mensaje; con `VITE_SHOW_LATENCY=true` la pantalla muestra cuánto tardó en llegar (RNF-04). `vuelta`, `total_vueltas`, `color_equipo` y `emitido_en` son opcionales. El lado del Motor está en `documentation/hu2-14-posiciones-en-vivo.md`.

## Apuestas dinámicas (HU2-08)

En `/carrera`, el panel «Apuesta en vivo» (`dinamicas/PanelDinamico.tsx`)
escucha el mensaje `mercado_dinamico` del motor (`useMercadoDinamico`). Convive
con el mercado manual del P1 (`mercado_abierto/cerrado/liquidado`), que no cambia.

- **Fases:** abierto (se apuesta), cerrado (observación) y resuelto
  (`winning_option`). El cierre de un mercado que no se vio abierto se ignora.
- **Quien entra con un mercado ya abierto:** al montar se pide la foto inicial
  con `GET /api/dinamica-actual` (el Orquestador la lee del Motor), y además el
  motor reenvía el abierto cada 5 s. Recibir el mismo mercado abierto varias
  veces no cambia nada (opción elegida, monto ni apuesta hecha); un mensaje
  viejo no hace retroceder la fase.
- **Cuenta regresiva** con `closes_at`: solo informativa; el motor cierra con el
  tiempo de carrera (RNF-19) y rechaza lo que llegue tarde.
- **Antes de confirmar (RF-09):** «si aciertas recibes monto × multiplicador»
  (truncado como el motor y Pagos) y el modo. El modo sale de
  `GET /api/eventos/{event_id}` (inscrito con torneo `activo` = torneo, si no
  individual; `documentation/orquestador-api.md` §3.4). Si esa petición falla,
  dice «el modo se confirma al apostar» (`dinamicas/api.ts`, `obtenerEvento`).
- **Apostar:** `POST /api/apuestas {mercado_id, opcion, monto}` (§3.6) con una
  `Idempotency-Key` por intento (`dinamicas/apuesta.ts`): los reintentos la
  reutilizan y solo se renueva tras un éxito o si cambian mercado, opción o
  monto. Los errores del contrato se leen por `codigo` (`ErrorHttp.codigo`).

## Visor de pista (HU2-15)

El visor es un componente en C# / Blazor WebAssembly (`services/visor`) que se usa como
el elemento HTML `<visor-pista>`. React no le pasa datos: el visor abre su propio
WebSocket a `/api/ws` y dibuja solo. `/carrera` le dice a quién seguir:

```tsx
<visor-pista seguir="44" mostrar-codigos="true" />
```

| Archivo | Qué hace |
| --- | --- |
| `visor/cargarVisor.ts` | Carga `/_framework/blazor.webassembly.js` una sola vez y solo al abrir `/carrera`; espera a que exista `<visor-pista>` |
| `visor/VisorPista.tsx` | Tarjeta del mockup 07: el elemento, el botón «Mostrar códigos» y el aviso si el visor no carga |
| `visor/PanelSiguiendo.tsx` | Tarjeta «Siguiendo» con el piloto resaltado |
| `posiciones/TablaPosiciones.tsx` | Con `alSeguir`, cada piloto es un botón que lo sigue en el visor |

Mientras el jugador no elige, el visor sigue al líder.

**Dónde están los archivos.** El Dockerfile publica el visor con el SDK de .NET (contexto
adicional `visor` del compose) y copia `_framework/` y `_content/` a `dist/`.
`server/servidor.mjs` los sirve con `application/wasm`, responde 404 (no `index.html`)
si falta uno y manda la versión `.br` si el navegador acepta Brotli. Por eso la imagen
del Front se construye con `docker compose build front`; un `docker build` solo de
`services/front` no tiene el código del visor. Con `npm run dev` no hay `_framework/` y
la tarjeta muestra «Visor no disponible».

## Página del usuario con SSR (HU2-03)

`/mi-pagina` no la pinta React en el navegador: la arma el **servidor Node**
del Front (`server/servidor.mjs`), que es lo que corre en el contenedor
`front` (puerto interno 3000, vista de despliegue).

1. El navegador pide `GET /mi-pagina` (navegación completa: el enlace «Mi
   página» del header es un `<a>`, no un `NavLink`).
2. El servidor Node pide `GET {GATEWAY_URL}/api/pagina-usuario` reenviando la
   cookie del jugador. El Gateway la valida con `auth_request` y el
   Orquestador junta Usuarios, Pagos y Motor en una sola respuesta.
3. `src/ssr/entry-servidor.tsx` renderiza `PaginaUsuario` con
   `renderToString` y mete las mismas props en `window.__PAGINA__`.
   «Ver código fuente» ya muestra perfil, saldo, eventos, apuestas activas y
   las últimas 10 transacciones.
4. En el navegador, `src/ssr/entry-cliente.tsx` hace `hydrateRoot`: conecta
   los botones (Salir, Actualizar) al HTML que ya llegó, sin volver a pedir datos.

Sin sesión, `/mi-pagina` redirige a `/login`. Si Pagos no responde, la página
sale con el perfil y un aviso en cada sección que faltó. Las fechas usan zona
`America/Bogota` y locale `es-CO` fijos para que el HTML del servidor y el del
navegador coincidan (si no, React avisa que la hidratación no coincide).

`npm run build` hace dos builds: el del navegador (`dist/`, con la SPA y la
entrada de hidratación, más `dist/.vite/manifest.json`) y el del servidor
(`dist-ssr/`). Después, `npm start` levanta el servidor con `PORT` y
`GATEWAY_URL`. La forma probada es el contenedor, con el sistema arriba (`docker compose up --build`):
fuera de Docker el Gateway solo publica 80 (que redirige a HTTPS) y 443 con un
certificado de la CA local, así que `GATEWAY_URL=http://localhost` ya no sirve.

El resto de rutas las sirve el mismo servidor desde `dist/`, con caída a
`index.html` para React Router. `GET /health` es el healthcheck del contenedor.

## Problemas abiertos

- **`/api/pagos` y `/api/motor` (P1).** `api/config.ts` y `vite.config.ts` aún los usan para
  `/estado` (`GET /health` de Pagos y del Motor) y para el mercado manual del P1
  (`mercados/api.ts`: `GET /mercados/actual`, `POST /mercados`; `apuestas/api.js`).
  En Docker el Gateway no tiene esas rutas: caen en `/api/` y van al Orquestador, que
  no las expone. En desarrollo el proxy apunta a `localhost:8000` y `localhost:8080`,
  que compose ya no publica. Queda atado a la decisión sobre el flujo P1
  (`documentation/limpieza-prototipo-1.md`).
- **Proxy de desarrollo hacia el Gateway.** `PROXY_GATEWAY` por defecto es
  `http://localhost:80`, que ahora responde 301 a HTTPS. No está verificado que
  `npm run dev` funcione contra el Gateway sin ajustar el proxy.

## Estilo

Los colores, fuentes y medidas salen de los mockups del equipo y están en `estilos/tokens.css`. Usa esas variables (`var(--accent)`, `var(--surface)`...) y las clases de `estilos/base.css` en vez de valores sueltos. Para estilos propios de un componente, usa un CSS Module (`MiComponente.module.css`). Los botones y enlaces táctiles miden al menos 44 px de alto (`var(--tap)`).
