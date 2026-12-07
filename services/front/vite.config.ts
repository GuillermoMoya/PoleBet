import { defineConfig } from "vitest/config";
import react from "@vitejs/plugin-react";

// En desarrollo el proxy reenvia al API Gateway del stack levantado con
// Docker (https://localhost; el puerto 80 solo redirige a HTTPS).
// PROXY_GATEWAY permite apuntar a otro lado si hace falta.
const GATEWAY = process.env.PROXY_GATEWAY ?? "https://localhost";

export default defineConfig(({ isSsrBuild }) => {
  // El certificado del Gateway lo firma la CA local (scripts/generar-certs.sh),
  // que Node no conoce: secure: false acepta ese certificado. Solo afecta al
  // servidor de desarrollo, no al build.
  const alGateway = { target: GATEWAY, changeOrigin: true, secure: false };

  return {
    plugins: [react()],
    server: {
      host: true,
      port: 5173,
      // El front habla con el Gateway por el mismo origen, como en Docker.
      // Asi la cookie de sesion viaja sola, tambien al abrir el WebSocket
      // (ws: true en /api, que incluye /api/ws).
      proxy: {
        "/api": {
          ...alGateway,
          ws: true,
          // changeOrigin solo cambia Host. El Motor acepta el WebSocket si el
          // Origin es el del propio sitio (o esta en ALLOWED_ORIGINS), y el de
          // Vite es http://localhost:5173: se reescribe al del Gateway, como
          // si la pagina se hubiera abierto alli.
          configure: (proxy) => {
            proxy.on("proxyReqWs", (peticion) => peticion.setHeader("origin", new URL(GATEWAY).origin));
          },
        },
        // Healthcheck del Gateway que consulta /estado.
        "/health": alGateway,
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
    // Vitest corre todas las pruebas del front (src/**/*.test.ts(x)).
    test: {
      environment: "jsdom",
      globals: true,
      setupFiles: ["./src/pruebas.setup.ts"],
      include: ["src/**/*.test.{ts,tsx}"],
      css: false,
    },
  };
});
