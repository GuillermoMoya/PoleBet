"""Escenario C4 (P4): graficas antes/despues a partir de las salidas de scripts/correr_c4.sh.

Genera en documentation/prototipo4/c4-circuit-breaker/:
  c4-latencia.png   p95 por segundo de GET /api/billetera (Orquestador -> Pagos)
  c4-en-vuelo.png   conexiones abiertas Gateway -> Orquestador (peticiones colgadas)

El eje x es el segundo de la prueba; la franja gris es la ventana con Pagos colgado.

Uso, desde la raiz del repo (sin instalar nada):
  docker run --rm -v "$PWD:/repo" -w /repo python:3.12-slim \
    sh -c "pip install -q matplotlib && python scripts/graficar_c4.py"
"""
import csv
import gzip
import os
from collections import defaultdict

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402

BASE = "documentation/prototipo4/c4-circuit-breaker"
FASES = [("antes", "Antes (sin breaker)", "#2a78d6"), ("despues", "Después (con breaker)", "#eb6834")]
TEXTO, TEXTO2, MUTED, GRID, FONDO = "#0b0b0b", "#52514e", "#898781", "#e1e0d9", "#fcfcfb"


def linea_de_tiempo(fase):
    """Lee linea-de-tiempo.txt: {evento: segundo epoch}."""
    with open(f"{BASE}/{fase}/salidas/linea-de-tiempo.txt") as f:
        return {e: int(t) for t, e in (l.split() for l in f if l.strip())}


def p95_por_segundo(fase, ruta):
    """p95 (ms) de las peticiones de la ruta, agrupadas por el segundo en que terminaron."""
    t = linea_de_tiempo(fase)
    por_seg = defaultdict(list)
    with gzip.open(f"{BASE}/{fase}/salidas/k6-peticiones.csv.gz", "rt") as f:
        for fila in csv.DictReader(f):
            # Cada ruta tiene su propio escenario de k6 con el mismo nombre.
            if fila["metric_name"] == "http_req_duration" and fila["scenario"] == ruta:
                por_seg[int(fila["timestamp"]) - t["inicio"]].append(float(fila["metric_value"]))
    # Un segundo sin respuestas (todas esperando) queda como hueco en la linea
    # en vez de unirse con una recta que no corresponde a ningun dato.
    xs = list(range(min(por_seg), max(por_seg) + 1))
    ys = []
    for s in xs:
        v = sorted(por_seg.get(s, []))
        ys.append(v[min(len(v) - 1, int(round(0.95 * (len(v) - 1))))] if v else float("nan"))
    return xs, ys


def en_vuelo(fase):
    """Conexiones Gateway -> Orquestador por segundo."""
    t = linea_de_tiempo(fase)
    xs, ys = [], []
    with open(f"{BASE}/{fase}/salidas/conexiones-gateway-orquestador.txt") as f:
        for l in f:
            partes = l.split()
            if len(partes) == 2 and partes[0].isdigit():
                xs.append(int(partes[0]) - t["inicio"])
                ys.append(int(partes[1]))
    return xs, ys


def base_grafica(titulo, ylabel):
    """Figura con el estilo comun: fondo, rejilla tenue, franja de Pagos colgado."""
    fig, ax = plt.subplots(figsize=(9, 4.2), dpi=150)
    fig.patch.set_facecolor(FONDO)
    ax.set_facecolor(FONDO)
    t = linea_de_tiempo("antes")
    pausa, vuelta = t["pausa"] - t["inicio"], t["vuelta"] - t["inicio"]
    ax.axvspan(pausa, vuelta, color=GRID, alpha=0.6, lw=0)
    ax.text((pausa + vuelta) / 2, 1.01, "Pagos colgado (docker pause)", transform=ax.get_xaxis_transform(),
            ha="center", va="bottom", fontsize=8.5, color=TEXTO2)
    ax.set_title(titulo, loc="left", fontsize=11.5, color=TEXTO, pad=22)
    ax.set_xlabel("segundo de la prueba", color=TEXTO2, fontsize=9)
    ax.set_ylabel(ylabel, color=TEXTO2, fontsize=9)
    ax.grid(axis="y", color=GRID, lw=0.6)
    ax.set_axisbelow(True)
    for lado in ("top", "right"):
        ax.spines[lado].set_visible(False)
    for lado in ("left", "bottom"):
        ax.spines[lado].set_color(MUTED)
    ax.tick_params(colors=MUTED, labelsize=8.5)
    ax.set_xlim(0, 122)
    return fig, ax


def cerrar(fig, ax, nombre):
    """Leyenda arriba a la derecha y guardado."""
    ax.legend(loc="upper right", frameon=False, fontsize=8.5, labelcolor=TEXTO2)
    fig.tight_layout()
    fig.savefig(f"{BASE}/{nombre}", facecolor=FONDO)
    plt.close(fig)
    print("escrito", f"{BASE}/{nombre}")


def main():
    """Genera las dos graficas."""
    fig, ax = base_grafica("GET /api/billetera — p95 por segundo (escala logarítmica)", "p95 (ms)")
    for fase, nombre, color in FASES:
        xs, ys = p95_por_segundo(fase, "billetera")
        ax.plot(xs, ys, color=color, lw=2, label=nombre)
        pico = max(y for y in ys if y == y)  # ignora los huecos (nan)
        ax.annotate(f"{pico / 1000:.1f} s" if pico >= 1000 else f"{pico:.0f} ms", (xs[ys.index(pico)], pico),
                    textcoords="offset points", xytext=(6, 4), fontsize=8.5, color=TEXTO2)
    ax.set_yscale("log")
    ax.set_ylim(3, 20000)
    cerrar(fig, ax, "c4-latencia.png")

    fig, ax = base_grafica("Peticiones en vuelo Gateway → Orquestador", "conexiones abiertas")
    for fase, nombre, color in FASES:
        xs, ys = en_vuelo(fase)
        ax.plot(xs, ys, color=color, lw=2, label=nombre)
        pico = max(ys)
        ax.annotate(f"máx. {pico}", (xs[ys.index(pico)], pico), textcoords="offset points",
                    xytext=(6, 4), fontsize=8.5, color=TEXTO2)
    ax.set_ylim(0, None)
    cerrar(fig, ax, "c4-en-vuelo.png")


if __name__ == "__main__":
    os.chdir(os.path.dirname(os.path.abspath(__file__)) + "/..")
    main()
