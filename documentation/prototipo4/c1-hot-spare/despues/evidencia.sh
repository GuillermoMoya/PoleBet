#!/usr/bin/env bash
# C1 — evidencia "después" (Pagos con 3 réplicas, Hot Spare). Se corre en el
# cluster con p4/replicacion-pagos aplicado y el Gateway arriba. La misma prueba
# del "antes", para superponer las curvas.
set -euo pipefail
NS=polebet
IP="${1:?uso: evidencia.sh <IP del servidor>}"
CA="${CA:-services/gateway/certs/ca.crt}"
OUT="$(dirname "$0")/salidas"
mkdir -p "$OUT"

echo "== 3 pods en nodos distintos =="
kubectl -n "$NS" get pods -o wide -l app=pagos | tee "$OUT/01-pods.txt"
kubectl -n "$NS" get endpoints pagos | tee "$OUT/02-endpoints-antes.txt"

echo "== carga de compras con k6 y borrado de un pod a mitad =="
k6 run --quiet -e BASE_URL="https://$IP" -e CACERT="$CA" \
  --summary-export "$OUT/03-k6-despues.json" scripts/carga_api.js &
K6=$!
sleep 5
POD="$(kubectl -n "$NS" get pods -l app=pagos -o jsonpath='{.items[0].metadata.name}')"
echo "-- borrando $POD --"
kubectl -n "$NS" get pods -w -l app=pagos > "$OUT/04-watch.txt" & WATCH=$!
kubectl -n "$NS" delete pod "$POD"
kubectl -n "$NS" get endpoints pagos | tee "$OUT/05-endpoints-durante.txt"
wait "$K6" || true
kill "$WATCH" 2>/dev/null || true
kubectl -n "$NS" get endpoints pagos | tee "$OUT/06-endpoints-despues.txt"

echo "== resumen =="
echo "Comparar 03-k6-despues.json con el 03-k6-antes.json del 'antes': se espera"
echo "ninguna o casi ninguna petición fallida, porque las otras réplicas ya atendían."
