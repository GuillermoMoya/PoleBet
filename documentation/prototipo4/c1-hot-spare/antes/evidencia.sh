#!/usr/bin/env bash
# C1 — evidencia "antes" (Pagos con 1 réplica). Se corre en el cluster, con
# p4/k8s-pagos aplicado (replicas: 1) y el Gateway arriba. No modifica nada salvo
# borrar un pod de Pagos, que el ReplicaSet repone.
#
# Guarda las salidas en este mismo directorio (antes/salidas/) y el JSON de k6
# junto a las capturas. NO es un punto de control oficial por sí mismo.
set -euo pipefail
NS=polebet
IP="${1:?uso: evidencia.sh <IP del servidor>}"
CA="${CA:-services/gateway/certs/ca.crt}"
OUT="$(dirname "$0")/salidas"
mkdir -p "$OUT"

echo "== un solo pod de Pagos =="
kubectl -n "$NS" get pods -o wide -l app=pagos | tee "$OUT/01-pods.txt"
kubectl -n "$NS" get endpoints pagos | tee "$OUT/02-endpoints.txt"

echo "== carga de compras con k6 (en segundo plano) y borrado del pod =="
# El script de compras es el de Michael/el equipo; aquí se asume scripts/carga_api.js
# apuntando a la compra de tokens. Ajustar VUS/duración según la demo.
k6 run --quiet -e BASE_URL="https://$IP" -e CACERT="$CA" \
  --summary-export "$OUT/03-k6-antes.json" scripts/carga_api.js &
K6=$!
sleep 5
echo "-- borrando el pod de Pagos a mitad de la prueba --"
kubectl -n "$NS" delete pod -l app=pagos
kubectl -n "$NS" get pods -w -l app=pagos & WATCH=$!
wait "$K6" || true
kill "$WATCH" 2>/dev/null || true

echo "== resumen =="
echo "Revisar en 03-k6-antes.json las peticiones fallidas (http_req_failed) y el"
echo "hueco sin servicio mientras no hubo ningún pod listo."
