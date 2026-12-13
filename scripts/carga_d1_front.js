// Escenario D1 (Load Balancer, Michael) - prueba de carga del Front.
//
// A diferencia de scripts/carga_d1.js (que solo le pega a /api/... y mide el
// Orquestador), este script pega a GET /mi-pagina: una pagina que el Front
// renderiza en el SERVIDOR (SSR) y que, para armarla, llama internamente al
// Orquestador. Asi que esta prueba si estresa el contenedor del Front (el
// trabajo de renderizar), no solo al Orquestador.
//
// Se corre para comparar "antes" (1 copia del Front) y "despues" (2 copias):
//   antes:   docker compose up -d --scale front=1
//   despues: docker compose up -d --scale front=2
//
// Uso (Git Bash):
//   VUS=50 DURATION=30s k6 run --insecure-skip-tls-verify scripts/carga_d1_front.js

import http from 'k6/http';
import { check, sleep } from 'k6';

const BASE_URL = __ENV.BASE_URL || 'https://localhost';
const EMAIL = __ENV.EMAIL || 'jugador-d1-front@prueba.com';
const PASSWORD = __ENV.PASSWORD || '12345678';

http.setResponseCallback(http.expectedStatuses(200, 201, 302, 400, 401, 403, 404, 409, 429, 503));

export const options = {
  vus: Number(__ENV.VUS || 1),
  duration: __ENV.DURATION || '30s',
  insecureSkipTLSVerify: true,
};

export function setup() {
  const registro = http.post(
    `${BASE_URL}/api/registro`,
    JSON.stringify({ nombre: 'Jugador D1 Front', email: EMAIL, contrasena: PASSWORD }),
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
  return { cookie };
}

export default function (data) {
  const res = http.get(`${BASE_URL}/mi-pagina`, {
    headers: { Cookie: data.cookie },
    timeout: '10s',
  });
  check(res, { 'mi-pagina: respuesta esperada': (r) => [200, 302, 503].includes(r.status) });
  sleep(1);
}
