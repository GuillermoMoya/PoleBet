// Enlaces del menu principal y utilidades del header. Los usan el Layout de la
// SPA y la pagina SSR del usuario (src/ssr/PaginaUsuario.tsx), asi las dos
// barras muestran siempre los mismos enlaces. Cada HU que agregue una
// pantalla la registra aqui.

import type { Rol } from "../auth/AuthContext";

export interface Enlace {
  a: string;
  texto: string;
  roles: Rol[]; // roles que ven el enlace
  // true = la pagina la arma el servidor (SSR, HU2-03): se abre con
  // navegacion completa para que la pida al servidor Node, no a React Router.
  servidor?: boolean;
}

export const ENLACES: Enlace[] = [
  { a: "/carrera", texto: "En vivo", roles: ["player"] },
  { a: "/eventos", texto: "Calendario", roles: ["player"] },
  { a: "/billetera", texto: "Billetera", roles: ["player"] },
  { a: "/mi-pagina", texto: "Mi página", roles: ["player"], servidor: true },
  { a: "/admin", texto: "Administración", roles: ["admin"] },
];

export function enlacesPara(rol: Rol): Enlace[] {
  return ENLACES.filter((e) => e.roles.includes(rol));
}

// Iniciales para el circulo del usuario: "Jugador Demo" -> "JD".
export function iniciales(nombre: string): string {
  return nombre
    .split(/\s+/)
    .filter(Boolean)
    .slice(0, 2)
    .map((parte) => parte[0].toUpperCase())
    .join("");
}
