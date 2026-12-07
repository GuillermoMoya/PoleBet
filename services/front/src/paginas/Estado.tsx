// Pantalla /estado: diagnostico de lo que el navegador alcanza. Consulta el
// GET /health del API Gateway (mismo origen, fuera de /api) y muestra el
// estado del WebSocket del motor. Los demas servicios no se publican: el
// navegador solo habla con el Gateway.

import { useEffect, useState } from "react";
import { useWs } from "../api/WsContexto";

interface Salud {
  ok: boolean;
  texto: string;
}

// Consulta GET /health del Gateway y devuelve su respuesta como texto. Va con
// fetch directo y no con http.ts porque esa ruta no esta bajo /api.
function useSaludGateway(): Salud {
  const [salud, setSalud] = useState<Salud>({ ok: false, texto: "cargando..." });

  useEffect(() => {
    const control = new AbortController();
    fetch("/health", { signal: control.signal })
      .then(async (resp) => {
        const texto = await resp.text();
        setSalud({ ok: resp.ok, texto: resp.ok ? texto : `error: HTTP ${resp.status}` });
      })
      .catch((error: Error) => {
        if (!control.signal.aborted) setSalud({ ok: false, texto: `error: ${error.message}` });
      });
    return () => control.abort();
  }, []);

  return salud;
}

// Tarjeta con el estado de una pieza de la infraestructura.
function Tarjeta({ titulo, ok, texto }: { titulo: string; ok: boolean; texto: string }) {
  return (
    <section className="tarjeta">
      <h2 className="titulo-seccion">
        {titulo} {ok ? "✅" : "⏳"}
      </h2>
      <code style={{ wordBreak: "break-all" }}>{texto}</code>
    </section>
  );
}

export default function Estado() {
  const gateway = useSaludGateway();
  const { estado } = useWs();

  return (
    <>
      <h1 className="titulo-pagina">Estado del sistema</h1>
      <Tarjeta titulo="API Gateway" ok={gateway.ok} texto={gateway.texto} />
      {/* El WebSocket solo se abre con sesion: sin ella queda "cerrada". */}
      <Tarjeta titulo="WebSocket (motor)" ok={estado === "abierta"} texto={`conexión ${estado}`} />
    </>
  );
}
