// Rutas de la app. Cada historia de usuario tiene su pantalla en src/paginas/;
// para completar una, se reemplaza el contenido de su archivo.
//
//   /registro   HU2-01                  publica
//   /login      HU2-02                  publica
//   /carrera    HU2-08/11/13/14/15      jugador
//   /eventos    HU2-05/06/07/09         jugador
//   /billetera  HU2-04                  jugador
//   /admin      aviso: usar la CLI      solo admin
//   /estado     diagnostico             publica
//
// /mi-pagina (HU2-03) no esta aqui: la arma el servidor Node con SSR.

import { Navigate, Route, Routes } from "react-router-dom";
import { useAuth } from "./auth/AuthContext";
import RutaProtegida from "./auth/RutaProtegida";
import { BilleteraProvider } from "./billetera/BilleteraContexto";
import RecargaPorResultado from "./billetera/RecargaPorResultado";
import Layout from "./componentes/Layout";
import Admin from "./paginas/Admin";
import Billetera from "./paginas/Billetera";
import Calendario from "./paginas/Calendario";
import Carrera from "./paginas/Carrera";
import Estado from "./paginas/Estado";
import Login from "./paginas/Login";
import NoEncontrada from "./paginas/NoEncontrada";
import Registro from "./paginas/Registro";

// Pantalla de inicio segun quien entra: el jugador va a la carrera, el admin
// a /admin y quien no tiene sesion al login.
function Inicio() {
  const { usuario } = useAuth();
  if (!usuario) return <Navigate to="/login" replace />;
  return <Navigate to={usuario.rol === "admin" ? "/admin" : "/carrera"} replace />;
}

export default function App() {
  // BilleteraProvider va aqui (y no en main.tsx) porque lo usan el header y
  // /billetera; asi cualquier montaje de <App /> lo trae, tambien en las pruebas.
  return (
    <BilleteraProvider>
      {/* El saldo se recarga con cada resultado_apuesta, en cualquier pantalla */}
      <RecargaPorResultado />
      <Routes>
        <Route element={<Layout />}>
          <Route index element={<Inicio />} />

          {/* Publicas */}
          <Route path="/registro" element={<Registro />} />
          <Route path="/login" element={<Login />} />
          <Route path="/estado" element={<Estado />} />

          {/* Solo jugador */}
          <Route element={<RutaProtegida roles={["player"]} />}>
            <Route path="/carrera" element={<Carrera />} />
            <Route path="/billetera" element={<Billetera />} />
            <Route path="/eventos" element={<Calendario />} />
          </Route>

          {/* Solo admin */}
          <Route element={<RutaProtegida roles={["admin"]} />}>
            <Route path="/admin" element={<Admin />} />
          </Route>

          <Route path="*" element={<NoEncontrada />} />
        </Route>
      </Routes>
    </BilleteraProvider>
  );
}
