#!/usr/bin/env bash
# Carga keep-alive contra el "Pagos falso" y conteo de peticiones por replica.
# Uso: ./carga.sh <nombre-salida>   (escribe salidas/<nombre-salida>.txt)
# fortio -c 2 abre 2 conexiones y las reutiliza, como el http.Client de Go.
set -euo pipefail
NS=d2-proto
SALIDA="$(dirname "$0")/salidas/$1.txt"
DESDE=$(date -u +%Y-%m-%dT%H:%M:%SZ)
sleep 1
{
  echo "# fortio load -c 2 -qps 50 -t 60s http://pagos:8000/api  ($DESDE)"
  kubectl -n "$NS" exec deploy/orquestador -c fortio -- \
    fortio load -quiet -c 2 -qps 50 -t 60s http://pagos:8000/api 2>&1 \
    | grep -E "^Sockets used|^Code |^# target|^All done|Aggregated Function Time"
  echo
  echo "# Peticiones GET /api atendidas por cada replica (kubectl logs --since-time)"
  TOTAL=0
  declare -A N
  for p in $(kubectl -n "$NS" get pods -l app=pagos -o jsonpath='{.items[*].metadata.name}'); do
    N[$p]=$(kubectl -n "$NS" logs "$p" -c whoami --since-time="$DESDE" | grep -c 'GET /api' || true)
    TOTAL=$((TOTAL + N[$p]))
  done
  for p in "${!N[@]}"; do
    awk -v p="$p" -v n="${N[$p]}" -v t="$TOTAL" 'BEGIN{printf "%-28s %6d  %5.1f %%\n", p, n, (t? 100*n/t : 0)}'
  done | sort
  echo "total                        $TOTAL"
} | tee "$SALIDA"
