// Pantalla /admin: inicio del administrador en la web. La administracion
// (simulacion, resumen financiero, rentabilidad, horarios y participacion) se
// hace desde la CLI (services/cli, HU2-17), que habla con Admin por el
// Gateway. Esta pagina solo lo indica, para que el login del admin llegue a
// una pantalla valida (auth/destino.ts).

export default function Admin() {
  return (
    <section className="tarjeta" style={{ display: "flex", flexDirection: "column", gap: 12 }}>
      <h1 className="titulo-pagina">Administración</h1>
      <p className="texto-secundario" style={{ margin: 0 }}>
        La administración de PoleBet se hace desde la CLI del administrador, no desde la web. Con el sistema levantado,
        desde la raíz del repositorio:
      </p>
      <p style={{ margin: 0 }}>
        <code>docker compose run --rm cli</code>
      </p>
      <p className="texto-secundario" style={{ margin: 0 }}>
        Instrucciones completas en <code>services/cli/README.md</code>.
      </p>
    </section>
  );
}
