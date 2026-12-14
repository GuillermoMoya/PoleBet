#!/usr/bin/env bash
# D2 — evidencia "después" (CON malla: anotaciones aplicadas + rollout restart).
# No aplica manifiestos; kubectl apply/label los corre Daniel.
# Salidas en despues/salidas/NN-nombre.txt.
set -euo pipefail
NS=polebet
BASE_URL="${BASE_URL:?uso: BASE_URL=https://IP [VUS=30] [DURATION=60s] bash evidencia.sh}"
VUS="${VUS:-30}"
DURATION="${DURATION:-60s}"
DIR="$(cd "$(dirname "$0")" && pwd)"
K6="$DIR/../k6-compra-billetera.js"
OUT="$DIR/salidas"
mkdir -p "$OUT"
# Duración en segundos para --since de kubectl logs (acepta 60s, 2m).
case "$DURATION" in *m) SEG=$(( ${DURATION%m} * 60 ));; *s) SEG=${DURATION%s};; *) SEG=$DURATION;; esac

reparto() { # cuenta líneas de acceso por réplica de Pagos durante la prueba
  for p in $(kubectl -n "$NS" get pods -l app=pagos -o name); do
    n=$(kubectl -n "$NS" logs "$p" -c pagos --since="${SEG}s" 2>/dev/null | grep -E "\"(GET|POST) /" | grep -v "/health" | wc -l || true)
    echo "$p $n"
  done
}

captura() { # tcpdump Orquestador -> Pagos desde un contenedor efímero (puerto 8000, k8s/apps/pagos/service.yaml)
  # `kubectl debug` no acepta deploy/<nombre> en esta versión: se usa un pod. La salida se lee con
  # `kubectl logs -c <contenedor efímero>` (con -i se pierde al terminar el contenedor).
  POD=$(kubectl -n "$NS" get pod -l app=orquestador -o name | head -1)
  EF="tcpdump-$RANDOM"
  kubectl -n "$NS" debug "$POD" --image=nicolaka/netshoot --target=orquestador --container="$EF" \
    -- timeout 45 tcpdump -A -c 60 -i any "tcp port 8000" >/dev/null 2>&1
  sleep 8
  k6 run --quiet -e BASE_URL="$BASE_URL" -e VUS=2 -e DURATION=15s "$K6" >/dev/null || true
  for _ in $(seq 1 40); do # espera a que el contenedor efímero termine (puede tardar en bajar la imagen)
    kubectl -n "$NS" get "$POD" -o jsonpath="{.status.ephemeralContainerStatuses[?(@.name==\"$EF\")].state.terminated.reason}" 2>/dev/null | grep -q . && break; sleep 3
  done
  kubectl -n "$NS" logs "$POD" -c "$EF" | sed -E 's/(X-Internal-Service-Token: [0-9a-fA-F]{8})[0-9a-fA-F]+/\1…(recortado)/'
}

echo "== 0. linkerd check =="
{ linkerd check; linkerd check --proxy -n "$NS"; } | tee "$OUT/00-linkerd-check.txt"

echo "== 1. k6: compra y billetera =="
k6 run -e BASE_URL="$BASE_URL" -e VUS="$VUS" -e DURATION="$DURATION" \
  -e SUMMARY_OUT="$OUT/01-k6-percentiles.json" "$K6" | tee "$OUT/01-k6.txt"

echo "== 2. Pagos por réplica: linkerd viz y logs =="
{ linkerd viz stat pod -n "$NS" -l app=pagos; echo; reparto; } | tee "$OUT/02-reparto-por-replica.txt"

echo "== 3. Métricas por salto =="
{ linkerd viz stat deploy -n "$NS"
  echo; linkerd viz routes deploy/orquestador -n "$NS" --to svc/pagos
  echo; linkerd viz routes deploy/motor -n "$NS" --to svc/pagos; } | tee "$OUT/03-viz-stat-routes.txt"

echo "== 4. mTLS por arista =="
linkerd viz edges deploy -n "$NS" | tee "$OUT/04-edges.txt"

echo "== 5. kubectl top =="
kubectl top pod -n "$NS" | tee "$OUT/05-top.txt"

echo "== 6. tcpdump Orquestador -> Pagos (esperado: TLS ilegible) =="
captura | tee "$OUT/06-tcpdump.txt"
