/// <reference types="vite/client" />

// Variables de entorno que lee el front (ver .env.example).
interface ImportMetaEnv {
  readonly VITE_MOTOR_WS_URL?: string;
  readonly VITE_SHOW_LATENCY?: string;
}

interface ImportMeta {
  readonly env: ImportMetaEnv;
}
