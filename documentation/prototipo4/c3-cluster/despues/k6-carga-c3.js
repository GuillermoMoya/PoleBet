// Escenario C3 (Cluster, Tomás) — carga mínima para medir la interrupción al
// tumbar un nodo agente. Golpea /health del Gateway a ritmo constante: cada
// petición es un "¿el cluster me atiende?", sin lógica de negocio ni rate
// limiting que ensucie la medición.
//
// Uso (desde la raíz del repo), con el Gateway por Tailscale:
//   BASE_URL=https://100.77.200.64 k6 run --insecure-skip-tls-verify \
//     --summary-export=documentation/prototipo4/c3-cluster/despues/resultados-c3.json \
//     documentation/prototipo4/c3-cluster/despues/k6-carga-c3.js
//
// Mientras corre (DURATION por defecto 180s), en otra terminal se tumba un
// AGENTE (nunca el servidor) y luego se revive. El resumen final muestra:
//   - checks / http_req_failed: fracción de peticiones que fallaron
//   - la ventana de fallos ≈ la duración de la interrupción
//
// Variables: BASE_URL (obligatoria en el cluster), DURATION (180s), RPS (10).

import http from 'k6/http';
import { check } from 'k6';
import { Counter } from 'k6/metrics';

const BASE_URL = __ENV.BASE_URL || 'https://localhost';
const fallos = new Counter('peticiones_fallidas');

export const options = {
  scenarios: {
    salud: {
      executor: 'constant-arrival-rate',
      rate: Number(__ENV.RPS || 10), // peticiones por segundo, constante
      timeUnit: '1s',
      duration: __ENV.DURATION || '180s',
      preAllocatedVUs: 20,
      maxVUs: 50,
    },
  },
  insecureSkipTLSVerify: true,
  // Umbral informativo: no corta la prueba, solo marca si hubo fallos.
  thresholds: { http_req_failed: ['rate<1'] },
};

export default function () {
  const r = http.get(`${BASE_URL}/health`, { timeout: '5s' });
  const ok = check(r, { 'health 200': (res) => res.status === 200 });
  if (!ok) fallos.add(1);
}
