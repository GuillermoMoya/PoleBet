// Escenario C4 (P4) - Circuit Breaker. Carga constante sobre rutas que
// dependen de Pagos y sobre rutas que NO dependen de Pagos, mientras
// scripts/correr_c4.sh pausa Pagos a mitad de la prueba.
//
// Se usa tasa constante (constant-arrival-rate) y no usuarios fijos: asi el
// antes y el despues reciben exactamente las mismas peticiones por segundo, y
// si las respuestas se demoran, k6 abre mas usuarios virtuales en vez de
// mandar menos carga. La cantidad de peticiones colgadas se ve en vus.
//
//   billetera   GET  /api/billetera           Orquestador -> Pagos
//   compra      POST /api/billetera/compras   Orquestador -> Pagos (con Idempotency-Key)
//   posiciones  GET  /api/posiciones          Orquestador -> Motor (no toca Pagos)
//   ws          /api/ws abierto toda la prueba (Motor; no debe cortarse)
//
// Total ~17 peticiones/s, por debajo del limite de 50/s por IP del Gateway
// (escenario 5 del P3): no hace falta subirlo.
//
// Uso: lo corre scripts/correr_c4.sh. A mano:
//   docker run --rm --network host -v "$PWD/scripts:/s:ro" grafana/k6:1.4.2 run /s/c4_circuit_breaker.js
import http from 'k6/http';
import ws from 'k6/ws';
import { check } from 'k6';
import { Counter } from 'k6/metrics';
import exec from 'k6/execution';

const BASE_URL = __ENV.BASE_URL || 'https://localhost';
const WS_URL = BASE_URL.replace(/^http/, 'ws') + '/api/ws';
const DURACION = __ENV.DURACION || '120s';
const EMAIL = __ENV.EMAIL || 'c4.jugador@polebet.co';
const PASSWORD = __ENV.PASSWORD || 'Clave-c4-breaker-123';

// 200/201 son exito; 404 en posiciones es "no hay carrera en curso", que
// tambien prueba que el Motor respondio. Un 503 o un timeout es fallo.
http.setResponseCallback(http.expectedStatuses(200, 201, 404));

const wsCortes = new Counter('ws_cortes');
const wsMensajes = new Counter('ws_mensajes');

// escenario arma un escenario de tasa constante para una ruta.
function escenario(funcion, porSegundo) {
  return {
    executor: 'constant-arrival-rate',
    exec: funcion,
    rate: porSegundo,
    timeUnit: '1s',
    duration: DURACION,
    preAllocatedVUs: 20,
    maxVUs: 400,
  };
}

export const options = {
  insecureSkipTLSVerify: true,
  scenarios: {
    billetera: escenario('billetera', 10),
    compra: escenario('compra', 2),
    posiciones: escenario('posiciones', 5),
    ws: { executor: 'per-vu-iterations', exec: 'websocket', vus: 1, iterations: 1, maxDuration: DURACION },
  },
  // Umbrales siempre verdaderos: solo sirven para que el resumen traiga las
  // metricas separadas por ruta.
  thresholds: {
    'http_req_duration{ruta:billetera}': ['p(95)>=0'],
    'http_req_duration{ruta:compra}': ['p(95)>=0'],
    'http_req_duration{ruta:posiciones}': ['p(95)>=0'],
    'http_req_failed{ruta:billetera}': ['rate>=0'],
    'http_req_failed{ruta:compra}': ['rate>=0'],
    'http_req_failed{ruta:posiciones}': ['rate>=0'],
    ws_cortes: ['count>=0'],
  },
  summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
};

// setup registra (si hace falta) e inicia sesion con un jugador propio de la
// prueba; devuelve la cookie de sesion para todos los usuarios virtuales.
export function setup() {
  const json = { headers: { 'Content-Type': 'application/json' }, timeout: '15s' };
  const reg = http.post(`${BASE_URL}/api/registro`,
    JSON.stringify({ nombre: 'Jugador C4', email: EMAIL, contrasena: PASSWORD }), json);
  if (![201, 409].includes(reg.status)) {
    throw new Error(`No se pudo registrar: ${reg.status} ${reg.body}`);
  }
  const res = http.post(`${BASE_URL}/api/auth/login`, JSON.stringify({ email: EMAIL, password: PASSWORD }), json);
  if (res.status !== 200) {
    throw new Error(`No se pudo iniciar sesion: ${res.status} ${res.body}`);
  }
  return { cookie: `session=${res.cookies.session[0].value}` };
}

// pedir manda una peticion con la cookie y la etiqueta de la ruta.
function pedir(data, metodo, ruta, etiqueta, cuerpo, extra) {
  const params = {
    headers: Object.assign({ Cookie: data.cookie, 'Content-Type': 'application/json' }, extra || {}),
    tags: { ruta: etiqueta },
    timeout: '15s',
  };
  return http.request(metodo, `${BASE_URL}${ruta}`, cuerpo, params);
}

export function billetera(data) {
  const r = pedir(data, 'GET', '/api/billetera', 'billetera');
  check(r, { 'billetera 200': (x) => x.status === 200 }, { ruta: 'billetera' });
}

// Cada compra lleva su propia clave: son compras distintas de 1000 COP.
export function compra(data) {
  const clave = `c4-${exec.scenario.iterationInTest}-${Date.now()}`;
  const r = pedir(data, 'POST', '/api/billetera/compras', 'compra',
    JSON.stringify({ monto_cop: 1000 }), { 'Idempotency-Key': clave });
  check(r, { 'compra 201': (x) => x.status === 201 }, { ruta: 'compra' });
}

export function posiciones(data) {
  const r = pedir(data, 'GET', '/api/posiciones', 'posiciones');
  check(r, { 'posiciones responde (200/404)': (x) => [200, 404].includes(x.status) }, { ruta: 'posiciones' });
}

// websocket abre /api/ws y lo deja abierto hasta el final; si se cierra antes,
// cuenta un corte.
export function websocket(data) {
  const ms = parseInt(DURACION, 10) * 1000 - 2000;
  let cerradoPorMi = false;
  const res = ws.connect(WS_URL, { headers: { Cookie: data.cookie, Origin: BASE_URL } }, (socket) => {
    socket.on('message', () => wsMensajes.add(1));
    socket.on('close', () => { if (!cerradoPorMi) wsCortes.add(1); });
    socket.setTimeout(() => { cerradoPorMi = true; socket.close(); }, ms);
  });
  check(res, { 'ws abrio (101)': (r) => r && r.status === 101 });
}
