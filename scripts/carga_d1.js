// Escenario D1 (Load Balancer, Michael) - prueba de carga del flujo real del
// jugador: billetera, calendario de eventos/mercados y apuesta.
//
// Se corre dos veces para comparar "antes" y "despues" del balanceador:
//   antes:   docker compose up -d --scale orquestador=1 --scale front=1
//   despues: docker compose up -d --scale orquestador=3 --scale front=2
//
// Uso (Git Bash):
//   BASE_URL=https://localhost k6 run --insecure-skip-tls-verify scripts/carga_d1.js
//
// Para empezar con pocos usuarios (probar que el script funciona):
//   VUS=1 DURATION=30s k6 run --insecure-skip-tls-verify scripts/carga_d1.js
// Para la medicion real, subir de a poco (correr una vez por cada etapa):
//   VUS=50  DURATION=30s k6 run --insecure-skip-tls-verify scripts/carga_d1.js
//   VUS=100 DURATION=30s k6 run --insecure-skip-tls-verify scripts/carga_d1.js
//   VUS=200 DURATION=30s k6 run --insecure-skip-tls-verify scripts/carga_d1.js
//   VUS=400 DURATION=30s k6 run --insecure-skip-tls-verify scripts/carga_d1.js
//
// Ojo: el limite de peticiones (Escenario 5) puede frenar esta prueba. Si
// salen muchos 429, sube temporalmente el limite en
// services/gateway/limites-zonas.conf, corre la prueba, y despues restauralo
// y repite la evidencia "despues" del rate limiting (se la pidio el profe).

import http from 'k6/http';
import { check, sleep } from 'k6';
import { Counter, Trend } from 'k6/metrics';

const BASE_URL = __ENV.BASE_URL || 'https://localhost';
const EMAIL = __ENV.EMAIL || 'jugador-d1@prueba.com';
const PASSWORD = __ENV.PASSWORD || '12345678';

// Cuenta aparte las respuestas 429 (rate limiting) y los fallos reales.
const limitadas = new Counter('respuestas_429');
const sinMercado = new Counter('sin_mercado_para_apostar');
const duracionBilletera = new Trend('duracion_billetera', true);
const duracionEventos = new Trend('duracion_eventos', true);
const duracionApuesta = new Trend('duracion_apuesta', true);

// Los 429 no cuentan como fallo: asi http_req_failed solo muestra errores
// reales (5xx, timeouts). 401/403/404/409/422 tampoco son "fallos" de
// infraestructura aqui, son respuestas normales del negocio bajo carga.
http.setResponseCallback(
  http.expectedStatuses(200, 201, 400, 401, 403, 404, 409, 422, 429),
);

export const options = {
  vus: Number(__ENV.VUS || 1),
  duration: __ENV.DURATION || '30s',
  insecureSkipTLSVerify: true,
};

// setup() corre una sola vez, antes de los usuarios virtuales: registra (si
// hace falta) e inicia sesion, y busca un mercado abierto para apostar.
export function setup() {
  const registro = http.post(
    `${BASE_URL}/api/registro`,
    JSON.stringify({ nombre: 'Jugador D1', email: EMAIL, contrasena: PASSWORD }),
    { headers: { 'Content-Type': 'application/json' }, timeout: '10s' },
  );
  if (registro.status !== 201 && registro.status !== 409) {
    throw new Error(`No se pudo registrar: ${registro.status} ${registro.body}`);
  }

  const login = http.post(
    `${BASE_URL}/api/auth/login`,
    JSON.stringify({ email: EMAIL, password: PASSWORD }),
    { headers: { 'Content-Type': 'application/json' }, timeout: '10s' },
  );
  if (login.status !== 200) {
    throw new Error(`No se pudo loguear: ${login.status} ${login.body}`);
  }
  const cookie = `session=${login.cookies.session[0].value}`;

  // Busca un mercado abierto en el primer evento programado/en curso, para
  // que todos los VUs tengan a donde apostar. Si no hay, la prueba sigue sin
  // apostar (solo billetera + eventos).
  let mercadoId = null;
  const eventos = http.get(`${BASE_URL}/api/eventos`, { headers: { Cookie: cookie } });
  if (eventos.status === 200) {
    const lista = JSON.parse(eventos.body).eventos || [];
    for (const ev of lista) {
      const detalle = http.get(`${BASE_URL}/api/eventos/${ev.evento_id}`, {
        headers: { Cookie: cookie },
      });
      if (detalle.status !== 200) continue;
      const mercados = JSON.parse(detalle.body).mercados_estaticos || [];
      const abierto = mercados.find((m) => m.estado === 'abierto');
      if (abierto) {
        mercadoId = abierto.mercado_id;
        break;
      }
    }
  }
  if (!mercadoId) {
    console.warn(
      'No se encontro ningun mercado abierto: la prueba solo hara billetera + eventos, sin apostar.',
    );
  }

  return { cookie, mercadoId };
}

// Cada iteracion de cada VU simula un jugador pidiendo su billetera, mirando
// el calendario y (si hay mercado) apostando.
export default function (data) {
  const headers = { Cookie: data.cookie };

  const billetera = http.get(`${BASE_URL}/api/billetera`, { headers, timeout: '10s' });
  duracionBilletera.add(billetera.timings.duration);
  if (billetera.status === 429) limitadas.add(1);
  check(billetera, { 'billetera: 200 o 429': (r) => [200, 429].includes(r.status) });

  const eventos = http.get(`${BASE_URL}/api/eventos`, { headers, timeout: '10s' });
  duracionEventos.add(eventos.timings.duration);
  if (eventos.status === 429) limitadas.add(1);
  check(eventos, { 'eventos: 200 o 429': (r) => [200, 429].includes(r.status) });

  if (data.mercadoId) {
    const idempotencyKey = `apuesta-d1:${__VU}:${__ITER}:${Date.now()}`;
    const apuesta = http.post(
      `${BASE_URL}/api/apuestas`,
      JSON.stringify({ mercado_id: data.mercadoId, opcion: 'si', monto: 10 }),
      {
        headers: {
          ...headers,
          'Content-Type': 'application/json',
          'Idempotency-Key': idempotencyKey,
        },
        timeout: '10s',
      },
    );
    duracionApuesta.add(apuesta.timings.duration);
    if (apuesta.status === 429) limitadas.add(1);
    check(apuesta, {
      'apuesta: respuesta esperada': (r) =>
        [200, 201, 400, 404, 409, 422, 429].includes(r.status),
    });
  } else {
    sinMercado.add(1);
  }

  sleep(1);
}
