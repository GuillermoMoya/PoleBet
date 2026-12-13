#!/usr/bin/env bash
# Escenario C4 (P4) - Circuit Breaker: corre la prueba de "Pagos colgado" en
# Docker Compose y guarda todo en documentation/prototipo4/c4-circuit-breaker/<fase>/salidas/.
#
# Línea de tiempo (la misma en el antes y el después):
#   0 s    arranca k6 (scripts/c4_circuit_breaker.js), 120 s de carga constante
#   20 s   docker pause arqui_pagos: Pagos queda colgado. El puerto sigue
#          aceptando conexiones pero nadie responde, así que cada llamada
#          espera su timeout completo (el peor caso; con `docker stop` el DNS
#          falla en milisegundos y no se vería el problema)
#   80 s   docker unpause arqui_pagos: Pagos vuelve
#   120 s  termina la carga
#
# Mientras corre, cada segundo cuenta las conexiones abiertas del Gateway al
# Orquestador (peticiones de jugadores en vuelo) y del Orquestador a Pagos.
# Al final guarda los logs del Orquestador y del Motor desde el inicio.
#
# Uso, desde la raíz del repo, con el sistema arriba (docker compose up -d):
#   scripts/correr_c4.sh antes      # con el código sin breaker
#   scripts/correr_c4.sh despues    # tras reconstruir orquestador y motor
#
# Variables opcionales: BASE_URL (por defecto https://localhost),
# PAUSA (20), VUELTA (80) y DURACION (120), en segundos.
set -euo pipefail

cd "$(dirname "$0")/.."

FASE="${1:-}"
[[ $FASE == antes || $FASE == despues ]] || { echo "Uso: scripts/correr_c4.sh antes|despues" >&2; exit 2; }

BASE_URL="${BASE_URL:-https://localhost}"
PAUSA="${PAUSA:-20}"
VUELTA="${VUELTA:-80}"
DURACION="${DURACION:-120}"
SALIDAS="documentation/prototipo4/c4-circuit-breaker/$FASE/salidas"
K6=grafana/k6:1.4.2
BUSYBOX=busybox:1.36
mkdir -p "$SALIDAS"

[[ $(docker inspect -f '{{.State.Running}}' arqui_pagos 2>/dev/null) == true ]] ||
    { echo "arqui_pagos no está corriendo: docker compose up -d" >&2; exit 1; }

# El Orquestador se busca por servicio y no por nombre: con el D1 ya no tiene
# container_name fijo (se escala con --scale). Si hay varias réplicas se mide
# la primera; la evidencia del C4 se tomó con una sola.
ORQUESTADOR=$(docker compose ps -q orquestador | head -n1)
[[ -n $ORQUESTADOR ]] || { echo "el Orquestador no está corriendo: docker compose up -d" >&2; exit 1; }

# contar CONTENEDOR PUERTO: corre un busybox en la red del contenedor que cada
# segundo imprime "segundo conexiones" hacia ese puerto (ESTABLISHED).
contar() {
    docker run -d --rm --network "container:$1" "$BUSYBOX" sh -c \
        "while true; do echo \"\$(date +%s) \$(netstat -tn 2>/dev/null | grep ':$2 ' | grep -c ESTABLISHED)\"; sleep 1; done"
}

# Pase lo que pase (Ctrl+C, error), Pagos vuelve y los contadores se apagan.
contadores=()
limpiar() {
    docker unpause arqui_pagos >/dev/null 2>&1 || true
    for c in "${contadores[@]}"; do docker rm -f "$c" >/dev/null 2>&1 || true; done
}
trap limpiar EXIT

contadores+=("$(contar arqui_gateway 8081)")
contadores+=("$(contar "$ORQUESTADOR" 8000)")
inicio=$(date +%s)
desde=$(date -u +%Y-%m-%dT%H:%M:%SZ)

echo "== C4 $FASE: k6 ${DURACION}s; Pagos se pausa en ${PAUSA}s y vuelve en ${VUELTA}s"
docker run --rm --network host -u "$(id -u):$(id -g)" \
    -v "$PWD/scripts:/s:ro" -v "$PWD/$SALIDAS:/out" \
    -e BASE_URL="$BASE_URL" -e DURACION="${DURACION}s" \
    "$K6" run --quiet --summary-export=/out/k6-resumen.json --out csv=/out/k6-peticiones.csv.gz \
    /s/c4_circuit_breaker.js >"$SALIDAS/k6-salida.txt" 2>&1 &
k6pid=$!

# esperar_hasta SEGUNDO: duerme hasta ese segundo desde el inicio.
esperar_hasta() { local falta=$((inicio + $1 - $(date +%s))); ((falta > 0)) && sleep "$falta"; return 0; }

esperar_hasta "$PAUSA"
docker pause arqui_pagos >/dev/null
echo "$(date +%s) pausa" >"$SALIDAS/linea-de-tiempo.txt"
echo "   $(date +%T) Pagos pausado"
esperar_hasta "$VUELTA"
docker unpause arqui_pagos >/dev/null
echo "$(date +%s) vuelta" >>"$SALIDAS/linea-de-tiempo.txt"
echo "   $(date +%T) Pagos de vuelta"

wait "$k6pid" || echo "   (k6 terminó con código $?; ver $SALIDAS/k6-salida.txt)"
# El resumen de k6 trae setup_data, que es la cookie de sesión del jugador de
# prueba: no se guarda en el repo.
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d.pop("setup_data", None); json.dump(d, open(p, "w"), indent=2)' \
    "$SALIDAS/k6-resumen.json" 2>/dev/null ||
    docker run --rm -v "$PWD/$SALIDAS:/out" python:3.12-slim python -c 'import json; p="/out/k6-resumen.json"; d=json.load(open(p)); d.pop("setup_data", None); json.dump(d, open(p, "w"), indent=2)'
{ echo "$inicio inicio"; cat "$SALIDAS/linea-de-tiempo.txt"; echo "$(date +%s) fin"; } >"$SALIDAS/linea-de-tiempo.tmp"
mv "$SALIDAS/linea-de-tiempo.tmp" "$SALIDAS/linea-de-tiempo.txt"

docker logs "${contadores[0]}" >"$SALIDAS/conexiones-gateway-orquestador.txt" 2>&1
docker logs "${contadores[1]}" >"$SALIDAS/conexiones-orquestador-pagos.txt" 2>&1
docker logs --since "$desde" "$ORQUESTADOR" >"$SALIDAS/log-orquestador.txt" 2>&1
docker logs --since "$desde" arqui_motor >"$SALIDAS/log-motor.txt" 2>&1

echo
echo "Salidas en $SALIDAS:"
ls -1 "$SALIDAS"
echo
grep -h "circuito" "$SALIDAS/log-orquestador.txt" "$SALIDAS/log-motor.txt" || echo "(ningún cambio de estado de circuito en los logs)"
