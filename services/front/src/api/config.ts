// Direcciones de los backends. El front no sabe de donde vienen los datos:
// solo conoce estas URLs, todas del mismo origen (el API Gateway).
//
//   - En Docker no se define ninguna VITE_*: docker-compose no pasa build
//     args y el Dockerfile no declara ARG, asi que la imagen usa los valores
//     por defecto de aqui.
//   - En desarrollo (`npm run dev`) el proxy de Vite reenvia /api al
//     Gateway, ver vite.config.ts.
//   - Las VITE_* opcionales (.env.example) se leen al compilar.

const env = import.meta.env;

// El REST entra por el API Gateway, que valida la sesion y lo manda al
// Orquestador o a Usuarios (T2-01).
export const API_URL = "/api";

// true = mostrar la latencia de los mensajes de posiciones (demo de RNF-04).
export const MOSTRAR_LATENCIA: boolean = env.VITE_SHOW_LATENCY === "true";

// Devuelve la URL completa del WebSocket del motor. Sin variable de entorno
// arma una del mismo origen (ws://host/api/ws): el API Gateway valida la
// sesion con auth_request y la manda al Difusor del Motor (T2-01, HU2-02).
export function urlWsMotor(): string {
  if (env.VITE_MOTOR_WS_URL) return `${env.VITE_MOTOR_WS_URL}/ws`;
  const protocolo = window.location.protocol === "https:" ? "wss:" : "ws:";
  return `${protocolo}//${window.location.host}${API_URL}/ws`;
}
