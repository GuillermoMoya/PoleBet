#!/usr/bin/env bash
# =============================================================================
# C1 - Hot Spare de Pagos: 3 CORRIDAS REALES del experimento antes/despues.
#
# Cada corrida mide la caida de un pod bajo carga, con 1 replica (ANTES) y con
# 3 replicas (DESPUES). Al final promedia las 3 corridas. Todos los datos son
# reales (ninguno simulado): el pod cliente golpea http://pagos:8000/health y se
# cuenta OK / fallos / segundos de corte en cada caso.
#
# USO (desde la raiz del repo, con KUBECONFIG apuntando al cluster):
#   KUBECONFIG=~/.kube/config documentation/prototipo4/c1-hot-spare/medir-3-corridas.sh
# Variables: KUBECTL (kubectl), NAMESPACE (polebet), CORRIDAS (3),
#            DURACION (seg de carga, 30), BORRAR_EN (seg para borrar el pod, 12)
# =============================================================================
set -uo pipefail
export MSYS_NO_PATHCONV=1

read -ra KC <<<"${KUBECTL:-kubectl}"
NS="${NAMESPACE:-polebet}"
CORRIDAS="${CORRIDAS:-3}"
DUR="${DURACION:-30}"
BORRAR_EN="${BORRAR_EN:-12}"
OUT="documentation/prototipo4/c1-hot-spare/despues/salidas/multi"
mkdir -p "$OUT"
CLIENTE=carga-c1

azul() { printf '\n\033[1;34m== %s ==\033[0m\n' "$*"; }
k() { "${KC[@]}" -n "$NS" "$@"; }

limpiar() { k delete pod "$CLIENTE" --ignore-not-found --wait=false >/dev/null 2>&1 || true; }
trap limpiar EXIT

# Pod cliente de carga (persistente mientras corre el experimento).
k delete pod "$CLIENTE" --ignore-not-found --wait=true >/dev/null 2>&1 || true
k run "$CLIENTE" --image=curlimages/curl:8.11.1 --restart=Never --command -- sleep 7200 >/dev/null
k wait --for=condition=Ready pod/"$CLIENTE" --timeout=120s | sed 's/^/  /'

# una_fase CORRIDA FASE REPLICAS: escala, espera, carga, borra un pod, guarda crudo
una_fase() {
    local corrida="$1" fase="$2" replicas="$3"
    local base="$OUT/c${corrida}-${fase}"
    k scale deploy/pagos --replicas="$replicas" >/dev/null
    k rollout status deploy/pagos --timeout=180s >/dev/null 2>&1 || true
    sleep 3
    k get pods -o wide -l app=pagos > "${base}-pods.txt" 2>&1

    local reps=$(( DUR * 5 ))
    k exec "$CLIENTE" -- sh -c "
        for i in \$(seq 1 $reps); do
            code=\$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 http://pagos:8000/health || echo 000)
            if [ \"\$code\" = 200 ]; then echo \"\$(date +%s.%N) OK\"; else echo \"\$(date +%s.%N) FALLO \$code\"; fi
            sleep 0.2
        done
    " > "${base}-carga.txt" 2>/dev/null &
    local CARGA=$!
    sleep "$BORRAR_EN"
    local victima
    victima=$(k get pods -l app=pagos -o jsonpath='{.items[0].metadata.name}')
    k delete pod "$victima" --wait=false >/dev/null 2>&1 || true
    wait "$CARGA"
}

# resumen ARCHIVO -> "total ok fallos corte"
resumen() {
    awk '
        { total++ }
        /FALLO|000/ { fallos++; t=$1; if (ini=="") ini=t; fin=t }
        END { corte=(ini=="")?0:(fin-ini); printf "%d %d %d %.1f", total, total-fallos, fallos, corte }
    ' "$1"
}

TABLA="$OUT/tabla-3-corridas.txt"
: > "$TABLA"
echo "Escenario C1 - Hot Spare de Pagos: 3 corridas reales (caida de un pod bajo carga)" | tee -a "$TABLA"
echo "Carga: 1 peticion cada 0.2s a /health durante ${DUR}s; pod borrado en ~${BORRAR_EN}s." | tee -a "$TABLA"
printf '%-9s %-8s %10s %6s %8s %9s\n' "corrida" "fase" "peticiones" "OK" "fallos" "corte(s)" | tee -a "$TABLA"

# Acumuladores para promedio
a_tot=0; a_ok=0; a_fal=0; a_cor=0
d_tot=0; d_ok=0; d_fal=0; d_cor=0

for c in $(seq 1 "$CORRIDAS"); do
    azul "Corrida $c de $CORRIDAS"
    una_fase "$c" "antes"   1
    una_fase "$c" "despues" 3
    read at aok afa aco <<<"$(resumen "$OUT/c${c}-antes-carga.txt")"
    read dt dok dfa dco <<<"$(resumen "$OUT/c${c}-despues-carga.txt")"
    printf '%-9s %-8s %10s %6s %8s %9s\n' "$c" "ANTES"   "$at" "$aok" "$afa" "$aco" | tee -a "$TABLA"
    printf '%-9s %-8s %10s %6s %8s %9s\n' "$c" "DESPUES" "$dt" "$dok" "$dfa" "$dco" | tee -a "$TABLA"
    a_tot=$((a_tot+at)); a_ok=$((a_ok+aok)); a_fal=$((a_fal+afa)); a_cor=$(awk "BEGIN{print $a_cor+$aco}")
    d_tot=$((d_tot+dt)); d_ok=$((d_ok+dok)); d_fal=$((d_fal+dfa)); d_cor=$(awk "BEGIN{print $d_cor+$dco}")
done

azul "Promedios ($CORRIDAS corridas)"
{
    echo
    echo "PROMEDIOS de $CORRIDAS corridas:"
    awk "BEGIN{printf \"  ANTES   (1 replica): peticiones=%.0f  OK=%.0f  fallos=%.1f  corte=%.1fs\n\", $a_tot/$CORRIDAS, $a_ok/$CORRIDAS, $a_fal/$CORRIDAS, $a_cor/$CORRIDAS}"
    awk "BEGIN{printf \"  DESPUES (3 replicas): peticiones=%.0f  OK=%.0f  fallos=%.1f  corte=%.1fs\n\", $d_tot/$CORRIDAS, $d_ok/$CORRIDAS, $d_fal/$CORRIDAS, $d_cor/$CORRIDAS}"
} | tee -a "$TABLA"

echo
echo "Datos crudos por corrida en: $OUT/  (cN-antes-carga.txt, cN-despues-carga.txt, *-pods.txt)"
echo "Tabla: $TABLA"
