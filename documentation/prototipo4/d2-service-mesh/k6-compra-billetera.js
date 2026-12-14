// D2 — carga sostenida de compras y consultas de billetera a través del Gateway.
// Login una vez en setup() (cookie session), como scripts/carga_api.js.
// Rutas reales: POST /api/billetera/compras (Idempotency-Key + monto_cop) y GET /api/billetera.
// Uso: k6 run -e BASE_URL=https://IP -e VUS=30 -e DURATION=60s k6-compra-billetera.js
import http from 'k6/http';
import { check } from 'k6';
import { textSummary } from 'https://jslib.k6.io/k6-summary/0.0.2/index.js';

const BASE_URL = __ENV.BASE_URL || 'http://localhost';
const EMAIL = __ENV.EMAIL || 'jugador@prueba.com';
const PASSWORD = __ENV.PASSWORD || '12345678';
const TOKENS_POR_COMPRA = Number(__ENV.TOKENS_POR_COMPRA || 1);

// 429 es válido: el rate limit del S5 puede responder durante la prueba.
http.setResponseCallback(http.expectedStatuses(200, 201, 429));

export const options = {
  vus: Number(__ENV.VUS || 30),
  duration: __ENV.DURATION || '60s',
  insecureSkipTLSVerify: true,
  // Sin umbral declarado k6 no crea la submétrica por etiqueta y el resumen por ruta sale null.
  thresholds: { 'http_req_duration{ruta:compra}': ['max>=0'], 'http_req_duration{ruta:billetera}': ['max>=0'] },
  summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
};

export function setup() {
  const login = http.post(
    `${BASE_URL}/api/auth/login`,
    JSON.stringify({ email: EMAIL, password: PASSWORD }),
    { headers: { 'Content-Type': 'application/json' }, timeout: '10s' },
  );
  if (login.status !== 200) {
    throw new Error(`No se pudo loguear: ${login.status} ${login.body}`);
  }
  const cookie = `session=${login.cookies.session[0].value}`;
  // La tasa la define Pagos: el monto debe ser múltiplo de cop_por_token.
  const b = http.get(`${BASE_URL}/api/billetera`, { headers: { Cookie: cookie } });
  if (b.status !== 200) {
    throw new Error(`No se pudo leer la billetera: ${b.status} ${b.body}`);
  }
  return { cookie, monto: b.json('cop_por_token') * TOKENS_POR_COMPRA };
}

export default function (data) {
  const headers = { Cookie: data.cookie, 'Content-Type': 'application/json' };

  const compra = http.post(
    `${BASE_URL}/api/billetera/compras`,
    JSON.stringify({ monto_cop: data.monto }),
    {
      headers: { ...headers, 'Idempotency-Key': `d2-${__VU}-${__ITER}-${Date.now()}` },
      timeout: '10s',
      tags: { ruta: 'compra' },
    },
  );
  check(compra, { 'compra 201 o 429': (r) => [201, 429].includes(r.status) });

  const saldo = http.get(`${BASE_URL}/api/billetera`, {
    headers,
    timeout: '10s',
    tags: { ruta: 'billetera' },
  });
  check(saldo, { 'billetera 200 o 429': (r) => [200, 429].includes(r.status) });
}

// Resumen estándar de k6 + p50/p95/p99 (global y por ruta).
export function handleSummary(data) {
  const f = (n) => {
    const m = data.metrics[n];
    return m ? { p50: m.values.med, p95: m.values['p(95)'], p99: m.values['p(99)'] } : null;
  };
  const out = {
    global: f('http_req_duration'),
    compra: f('http_req_duration{ruta:compra}'),
    billetera: f('http_req_duration{ruta:billetera}'),
    fallidas: data.metrics.http_req_failed ? data.metrics.http_req_failed.values.rate : null,
  };
  const res = {
    stdout: textSummary(data, { indent: ' ', enableColors: false }) + '\n' + JSON.stringify(out, null, 2) + '\n',
  };
  if (__ENV.SUMMARY_OUT) res[__ENV.SUMMARY_OUT] = JSON.stringify(out, null, 2);
  return res;
}
