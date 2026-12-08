// Pruebas de las rutas: placeholders, proteccion por sesion y por rol.
import { render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { WsProvider } from "./api/WsContexto";
import { ClienteWs, type SocketLike } from "./api/ws";
import App from "./App";
import { AuthProvider, type Usuario } from "./auth/AuthContext";
import { USUARIOS_SIMULADOS } from "./auth/usuariosPrueba";

// Socket que nunca abre: aqui no interesa el WebSocket.
const socketMudo = (): SocketLike => ({ onopen: null, onmessage: null, onclose: null, onerror: null, close() {} });

// Monta la app en la ruta dada con el usuario dado (null = sin sesion).
function abrir(ruta: string, usuario: Usuario | null) {
  render(
    <MemoryRouter initialEntries={[ruta]} future={{ v7_startTransition: true, v7_relativeSplatPath: true }}>
      <AuthProvider usuarioInicial={usuario}>
        <WsProvider cliente={new ClienteWs({ url: "ws://prueba/ws", crearSocket: socketMudo })}>
          <App />
        </WsProvider>
      </AuthProvider>
    </MemoryRouter>,
  );
}

// Las pantallas que piden datos al montar reciben un 404 inofensivo.
beforeEach(() => {
  vi.stubGlobal(
    "fetch",
    vi.fn(async () => ({ ok: false, status: 404, json: async () => ({}) })),
  );
});

describe("rutas", () => {
  // HU-01: /registro ya no es un placeholder (ver auth/registro.test.tsx).
  it("/registro es publica y muestra el formulario", () => {
    abrir("/registro", null);
    expect(screen.getByRole("heading", { name: "Crear cuenta" })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Crear cuenta" })).toBeInTheDocument();
  });

  // HU-02: /login ya no es un placeholder (ver auth/sesion.test.tsx).
  it("/login es publica y muestra el formulario", () => {
    abrir("/login", null);
    expect(screen.getByRole("heading", { name: "Iniciar sesión" })).toBeInTheDocument();
    expect(screen.getByLabelText("Correo")).toBeInTheDocument();
    expect(screen.getByLabelText("Contraseña")).toBeInTheDocument();
  });

  it("sin sesion, una ruta protegida lleva a /login", () => {
    abrir("/carrera", null);
    expect(screen.getByRole("heading", { name: "Iniciar sesión" })).toBeInTheDocument();
  });

  it("el jugador ve la carrera y la billetera", () => {
    abrir("/billetera", USUARIOS_SIMULADOS.player);
    expect(screen.getByRole("heading", { name: "Billetera" })).toBeInTheDocument();
  });

  it("el jugador no puede entrar a /admin", () => {
    abrir("/admin", USUARIOS_SIMULADOS.player);
    expect(screen.getByRole("heading", { name: "Acceso denegado" })).toBeInTheDocument();
    expect(screen.queryByRole("heading", { name: "Administración" })).not.toBeInTheDocument();
  });

  it("el admin entra a /admin, que lo manda a la CLI", () => {
    abrir("/admin", USUARIOS_SIMULADOS.admin);
    expect(screen.getByRole("heading", { name: "Administración" })).toBeInTheDocument();
    expect(screen.getByText("docker compose run --rm cli")).toBeInTheDocument();
    // Va dentro del Layout: el admin ve su enlace, no los del jugador.
    expect(screen.getByRole("link", { name: "Administración" })).toBeInTheDocument();
    expect(screen.queryByRole("link", { name: "En vivo" })).not.toBeInTheDocument();
  });

  it("/estado consulta el /health del Gateway", async () => {
    const fetchMock = vi.fn(async () => ({ ok: true, status: 200, text: async () => '{"estado":"ok","servicio":"gateway"}' }));
    vi.stubGlobal("fetch", fetchMock);
    abrir("/estado", null);
    expect(await screen.findByText('{"estado":"ok","servicio":"gateway"}')).toBeInTheDocument();
    expect(fetchMock).toHaveBeenCalledWith("/health", expect.anything());
  });

  it("la raiz lleva al jugador a /carrera", async () => {
    abrir("/", USUARIOS_SIMULADOS.player);
    expect(screen.getByRole("heading", { name: "Carrera en vivo" })).toBeInTheDocument();
    // Espera a que termine la carga inicial de posiciones (el 404 de arriba).
    expect(await screen.findByText("No hay una carrera en curso.")).toBeInTheDocument();
  });

  it("una ruta desconocida muestra la pagina no encontrada", () => {
    abrir("/no-existe", null);
    expect(screen.getByRole("heading", { name: "Página no encontrada" })).toBeInTheDocument();
  });
});
