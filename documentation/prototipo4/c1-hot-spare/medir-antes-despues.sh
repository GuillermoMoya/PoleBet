#!/usr/bin/env bash
# =============================================================================
# C1 - Hot Spare de Pagos: medicion ANTES (1 replica) vs DESPUES (3 replicas).
#
# Demuestra, con numeros, el escenario de calidad de CONFIABILIDAD: al caer un
# pod de Pagos, cuantas peticiones fallan y cuantos segundos queda sin servicio.
#   - 1 replica  -> ventana de corte mientras Kubernetes recrea el pod.
#   - 3 replicas -> las otras siguen atendiendo, 0 (o casi 0) fallos.
#
# No necesita k6 ni el Gateway: un pod cliente dentro del cluster golpea
# http://pagos:8000/health en un bucle y cuenta OK / fallos / segundos de corte.
# Un solo nodo basta (el reparto entre nodos del podAntiAffinity NO se mide aqui;
# eso es para el cluster multinodo).
#
# USO (desde la raiz del repo):
#   KUBECONFIG=~/.kube/config documentation/prototipo4/c1-hot-spare/medir-antes-despues.sh
# Variables:
#   KUBECTL (por defecto kubectl), NAMESPACE (polebet), DURACION (segundos de
#   cada corrida, por defecto 40), BORRAR_EN (segundo en que se borra un pod, 15)
# =============================================================================
set -uo pipefail
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")/../../.." || { echo "no encuentro la raiz del repo" >&2; exit 1; }

read -ra KC <<<"${KUBECTL:-kubectl}"
NS="${NAMESPACE:-polebet}"
DUR="${DURACION:-40}"
BORRAR_EN="${BORRAR_EN:-15}"
OUT="documentation/prototipo4/c1-hot-spare/despues/salidas"
mkdir -p "$OUT"
CLIENTE=carga-c1   # pod generador de carga

azul() { printf '\n\033[1;34m== %s ==\033[0m\n' "$*"; }

limpiar() { "${KC[@]}" -n "$NS" delete pod "$CLIENTE" --ignore-not-found --wait=false >/dev/null 2>&1 || true; }
trap limpiar EXIT

# --- despliegue base de Pagos (sin consumidor ni Gateway) -------------------
azul "Desplegando Pagos y su base"
"${KC[@]}" -n "$NS" apply -f k8s/apps/pagos/postgres-pagos.yaml | sed 's/^/  /'
"${KC[@]}" -n "$NS" apply -f k8s/apps/pagos/deployment.yaml -f k8s/apps/pagos/service.yaml | sed 's/^/  /'
"${KC[@]}" -n "$NS" rollout status statefulset/postgres-pagos --timeout=180s | sed 's/^/  /'

# pod cliente de carga (curl), persistente, dentro del cluster
"${KC[@]}" -n "$NS" delete pod "$CLIENTE" --ignore-not-found --wait=true >/dev/null 2>&1 || true
"${KC[@]}" -n "$NS" run "$CLIENTE" --image=curlimages/curl:8.11.1 --restart=Never --command -- sleep 3600 >/dev/null
"${KC[@]}" -n "$NS" wait --for=condition=Ready pod/"$CLIENTE" --timeout=120s | sed 's/^/  /'

# corrida FASE REPLICAS ARCHIVO: escala, espera, lanza carga, borra un pod a mitad
corrida() {
    local fase="$1" replicas="$2" archivo="$3"
    azul "$fase: Pagos con $replicas replica(s)"
    "${KC[@]}" -n "$NS" scale deploy/pagos --replicas="$replicas" >/dev/null
    "${KC[@]}" -n "$NS" rollout status deploy/pagos --timeout=180s | sed 's/^/  /'
    "${KC[@]}" -n "$NS" get pods -o wide -l app=pagos | tee "$OUT/${archivo}-pods.txt"

    # Bucle de carga dentro del pod cliente: una peticion cada ~0.2 s durante DUR
    # segundos; imprime 1 por OK (HTTP 200) y 0 por fallo, con marca de tiempo.
    local reps=$(( DUR * 5 ))
    "${KC[@]}" -n "$NS" exec "$CLIENTE" -- sh -c "
        for i in \$(seq 1 $reps); do
            code=\$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 http://pagos:8000/health || echo 000)
            if [ \"\$code\" = 200 ]; then echo \"\$(date +%s.%N) OK\"; else echo \"\$(date +%s.%N) FALLO \$code\"; fi
            sleep 0.2
        done
    " > "$OUT/${archivo}-carga.txt" 2>/dev/null &
    local CARGA=$!

    # A mitad de la carga, borrar un pod de Pagos
    sleep "$BORRAR_EN"
    local victima
    victima=$("${KC[@]}" -n "$NS" get pods -l app=pagos -o jsonpath='{.items[0].metadata.name}')
    echo "  -> borrando pod $victima (segundo ~$BORRAR_EN de la carga)"
    "${KC[@]}" -n "$NS" delete pod "$victima" --wait=false >/dev/null
    wait "$CARGA"

    # Resumen: OK, fallos y segundos de corte (ventana entre el primer y el
    # ultimo fallo consecutivo).
    awk -v fase="$fase" -v repl="$replicas" '
        { total++ }
        /FALLO|000/ { fallos++; t=$1; if (ini=="") ini=t; fin=t }
        END {
            corte = (ini=="") ? 0 : (fin - ini)
            printf "%-8s replicas=%s  peticiones=%d  OK=%d  fallos=%d  corte=%.1fs\n", fase, repl, total, total-fallos, fallos, corte
        }' "$OUT/${archivo}-carga.txt" | tee "$OUT/${archivo}-resumen.txt"
}

# La base se inicializa con 1 replica (crea las tablas) antes del ANTES.
corrida "ANTES"   1 "antes"
corrida "DESPUES" 3 "despues"

azul "Tabla comparativa"
{
    echo "Escenario C1 - Hot Spare de Pagos: caida de un pod bajo carga"
    echo "Carga: 1 peticion cada 0.2 s a http://pagos:8000/health durante ${DUR}s; pod borrado en ~${BORRAR_EN}s."
    echo
    cat "$OUT/antes-resumen.txt"
    cat "$OUT/despues-resumen.txt"
    echo
    echo "Interpretacion: con 1 replica hay una ventana de corte y peticiones fallidas"
    echo "mientras Kubernetes recrea el pod (arranque en frio). Con 3 replicas las otras"
    echo "siguen atendiendo: 0 o casi 0 fallos y sin corte. Eso demuestra, medible, que"
    echo "el Hot Spare mejora la disponibilidad ante la caida de un pod."
} | tee "$OUT/00-tabla-comparativa.txt"

azul "Listo"
echo "Evidencia en: $OUT/"
