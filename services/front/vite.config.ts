import { defineConfig } from "vitest/config";
import react from "@vitejs/plugin-react";

// Puertos por defecto de los backends en desarrollo. Las variables PROXY_*
// permiten apuntar a otro lado si hace falta.
const PAGOS_REAL = "http://localhost:8000";
const MOTOR_REAL = "http://localhost:8080";

export default defineConfig(({ isSsrBuild }) => {
  const destinoMotor = process.env.PROXY_MOTOR ?? MOTOR_REAL;
  const destinoPagos = process.env.PROXY_PAGOS ?? PAGOS_REAL;

  return {
    plugins: [react()],
    server: {
      host: true,
      port: 5173,
      // En desarrollo el front habla con los backends por el mismo origen
      // (/api/pagos y /api/motor). Asi la cookie de sesion viaja sola, tambien
      // al abrir el WebSocket (ws: true).
      proxy: {
        "/api/pagos": {
          target: destinoPagos,
          changeOrigin: true,
          rewrite: (ruta) => ruta.replace(/^\/api\/pagos/, ""),
        },
        "/api/motor": {
          target: destinoMotor,
          changeOrigin: true,
          ws: true,
          rewrite: (ruta) => ruta.replace(/^\/api\/motor/, ""),
        },
        // Prototipo 2: el resto de /api (sesion en Usuarios, registro y flujos
        // del Orquestador) entra por el API Gateway levantado con Docker
        // (puerto 80). Va de ultimo para no tapar /api/pagos ni /api/motor.
        "/api": {
          target: process.env.PROXY_GATEWAY ?? "http://localhost:80",
          changeOrigin: true,
          ws: true,
        },
      },
    },
    // HU2-03: dos builds.
    //   - Navegador (`vite build`): la SPA (index.html) y la entrada que hidrata
    //     la pagina SSR (src/ssr/entry-cliente.tsx). El manifest le dice al
    //     servidor Node que JS y CSS le tocan a esa pagina.
    //   - Servidor (`vite build --ssr`): src/ssr/entry-servidor.tsx en dist-ssr/.
    build: isSsrBuild
      ? {}
      : {
          manifest: true,
          rollupOptions: { input: { main: "index.html", pagina: "src/ssr/entry-cliente.tsx" } },
        },
    // Vitest corre todas las pruebas del front, incluida la de HU-06
    // (src/apuestas/api.test.ts).
    test: {
      environment: "jsdom",
      globals: true,
      setupFiles: ["./src/pruebas.setup.ts"],
      include: ["src/**/*.test.{ts,tsx}"],
      css: false,
    },
  };
});
