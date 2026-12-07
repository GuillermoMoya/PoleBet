// Marco comun de todas las pantallas: header (logo, navegacion, saldo y
// usuario) y debajo el contenido de la ruta actual.

import { Link, NavLink, Outlet, useNavigate } from "react-router-dom";
import { useAuth, type Rol } from "../auth/AuthContext";
import { useBilletera } from "../billetera/BilleteraContexto";
import estilos from "./Layout.module.css";

const numero = new Intl.NumberFormat("es-CO");

interface Enlace {
  a: string;
  texto: string;
  roles: Rol[]; // roles que ven el enlace
  // true = la pagina la arma el servidor (SSR, HU2-03): se abre con
  // navegacion completa para que la pida al servidor Node, no a React Router.
  servidor?: boolean;
}

// Enlaces del menu. Cada HU que agregue una pantalla la registra aqui.
const ENLACES: Enlace[] = [
  { a: "/carrera", texto: "En vivo", roles: ["player"] },
  { a: "/eventos", texto: "Calendario", roles: ["player"] },
  { a: "/billetera", texto: "Billetera", roles: ["player"] },
  { a: "/mi-pagina", texto: "Mi página", roles: ["player"], servidor: true },
  { a: "/admin", texto: "Administración", roles: ["admin"] },
];

// Iniciales para el circulo del usuario: "Jugador Demo" -> "JD".
function iniciales(nombre: string): string {
  return nombre
    .split(/\s+/)
    .filter(Boolean)
    .slice(0, 2)
    .map((parte) => parte[0].toUpperCase())
    .join("");
}

export default function Layout() {
  const { usuario, cerrarSesion, avisoAcceso, descartarAviso } = useAuth();
  const { saldo } = useBilletera();
  const navegar = useNavigate();

  // HU-02: cerrar sesion borra la cookie y vuelve a la pantalla de ingreso.
  async function salir() {
    await cerrarSesion();
    navegar("/login", { replace: true });
  }
  const enlaces = usuario ? ENLACES.filter((e) => e.roles.includes(usuario.rol)) : [];

  return (
    <div className={estilos.app}>
      <header className={estilos.header}>
        <div className={estilos.izquierda}>
          {/* Logo: barra roja inclinada + nombre */}
          <Link to="/" className={estilos.logo} aria-label="PoleBet, inicio">
            <span className={estilos.logoBarra} aria-hidden="true" />
            <span className={estilos.logoTexto}>
              POLE<span className={estilos.logoAcento}>BET</span>
            </span>
          </Link>

          {/* Navegacion principal, segun el rol */}
          {enlaces.length > 0 && (
            <nav className={estilos.nav} aria-label="Principal">
              {enlaces.map((e) =>
                e.servidor ? (
                  <a key={e.a} href={e.a} className={estilos.enlace}>
                    {e.texto}
                  </a>
                ) : (
                  <NavLink
                    key={e.a}
                    to={e.a}
                    className={({ isActive }) => (isActive ? `${estilos.enlace} ${estilos.enlaceActivo}` : estilos.enlace)}
                  >
                    {e.texto}
                  </NavLink>
                ),
              )}
            </nav>
          )}
        </div>

        {/* Lado derecho: saldo y usuario, o los accesos de quien no tiene sesion */}
        <div className={estilos.derecha}>
          {usuario ? (
            <>
              {usuario.rol === "player" && (
                // HU-03: saldo real; se actualiza solo al comprar tokens.
                <Link to="/billetera" className={estilos.saldo} aria-label={`Saldo: ${saldo === null ? "sin cargar" : `${numero.format(saldo)} PoleCoins`}`}>
                  <span className={estilos.saldoRombo} aria-hidden="true" />
                  {saldo === null ? "—" : numero.format(saldo)} PoleCoins
                </Link>
              )}
              <span className={estilos.avatar} title={usuario.nombre}>
                {iniciales(usuario.nombre)}
              </span>
              <button type="button" className={estilos.salir} onClick={salir}>
                Salir
              </button>
            </>
          ) : (
            <>
              <Link to="/login" className={estilos.enlace}>
                Ingresar
              </Link>
              <Link to="/registro" className="boton">
                Registrarme
              </Link>
            </>
          )}
        </div>
      </header>

      {/* Aviso global de acceso denegado (lo dispara un 403 en http.ts) */}
      {avisoAcceso && (
        <div className={estilos.aviso} role="alert">
          <span>{avisoAcceso}</span>
          <button type="button" className={estilos.avisoCerrar} onClick={descartarAviso}>
            Cerrar
          </button>
        </div>
      )}

      <main className={estilos.contenido}>
        <Outlet />
      </main>
    </div>
  );
}
