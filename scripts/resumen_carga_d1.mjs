// Lee todos los resumenes de k6 que guardo scripts/correr_carga_d1.sh (uno
// por nivel de usuarios, dentro de resultados/d1/<serie>/<vus>.json) y arma
// una tabla comparativa: % de error y p95 por serie y por nivel.
//
// Uso (Git Bash o PowerShell, con Node instalado):
//   node scripts/resumen_carga_d1.mjs
//
// No corre ninguna prueba; solo lee lo que ya quedo guardado en resultados/d1/.

import { readdirSync, readFileSync, writeFileSync, statSync } from "node:fs";
import { join } from "node:path";

const RAIZ = "resultados/d1";

function leerSerie(nombreSerie) {
  const carpeta = join(RAIZ, nombreSerie);
  const niveles = {};
  for (const archivo of readdirSync(carpeta)) {
    if (!archivo.endsWith(".json")) continue;
    const vus = Number(archivo.replace(".json", ""));
    const resumen = JSON.parse(readFileSync(join(carpeta, archivo), "utf8"));
    const metrics = resumen.metrics ?? {};
    const fallidas = metrics.http_req_failed?.value ?? null;
    const p95 = metrics.http_req_duration?.["p(95)"] ?? null;
    niveles[vus] = {
      error_pct: fallidas === null ? null : Math.round(fallidas * 10000) / 100,
      p95_ms: p95 === null ? null : Math.round(p95),
    };
  }
  return niveles;
}

let series;
try {
  series = readdirSync(RAIZ).filter((n) => !n.startsWith(".") && statSync(join(RAIZ, n)).isDirectory());
} catch {
  console.error(`No existe ${RAIZ}/. Corre primero scripts/correr_carga_d1.sh.`);
  process.exit(1);
}

const datos = Object.fromEntries(series.map((s) => [s, leerSerie(s)]));
const todosLosNiveles = [...new Set(series.flatMap((s) => Object.keys(datos[s]).map(Number)))].sort(
  (a, b) => a - b,
);

function tabla(campo, titulo) {
  const encabezado = ["VUs", ...series];
  const filas = todosLosNiveles.map((vus) => [
    vus,
    ...series.map((s) => datos[s][vus]?.[campo] ?? ""),
  ]);
  console.log(`\n${titulo}`);
  console.log(encabezado.join("\t"));
  for (const fila of filas) console.log(fila.join("\t"));
}

tabla("error_pct", "% de error por nivel y serie:");
tabla("p95_ms", "p95 (ms) por nivel y serie:");

writeFileSync(
  "resultados/d1/resumen.json",
  JSON.stringify({ niveles: todosLosNiveles, series: datos }, null, 2),
);
console.log("\nGuardado tambien en resultados/d1/resumen.json");
