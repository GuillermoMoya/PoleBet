#!/usr/bin/env bash
# C2 Service Discovery — evidencia DESPUÉS, en Kubernetes (sección 7.2 del
# Laboratorio 8).
#
# Corre los comandos de despues/README.md y guarda cada salida en
# despues/salidas/. Al final deja el Orquestador con las réplicas que tenía.
#
# Requisitos: kubectl apuntando al cluster, el sistema completo en el
# namespace polebet, y ca.crt de los certificados con los que se creó el
# Secret del Gateway.
#
# Uso, desde la raíz del repo (en Windows, con Git Bash):
#   GATEWAY=https://<IP del servidor> documentation/prototipo4/c2-service-discovery/despues/evidencia.sh
#
# Variables opcionales:
#   GATEWAY     URL del Gateway                   (por defecto https://localhost)
#   CURL_OPTS   opciones extra para curl (en Windows: --ssl-no-revoke)
#   DEBUG_NS    namespace del pod de prueba       (por defecto polebet). Si las
#               NetworkPolicy no le dejan el DNS a un pod sin etiqueta en polebet,
#               usar DEBUG_NS=default: los nombres van completos.
#   REPLICAS    réplicas para la prueba           (por defecto 3)
set -uo pipefail

cd "$(dirname "$0")/../../../.."

NS=polebet
GATEWAY="${GATEWAY:-https://localhost}"
CA="services/gateway/certs/ca.crt"
DEBUG_NS="${DEBUG_NS:-polebet}"
REPLICAS="${REPLICAS:-3}"
SALIDAS="documentation/prototipo4/c2-service-discovery/despues/salidas"
mkdir -p "$SALIDAS"

k() { kubectl -n "$NS" "$@"; }
paso() { echo; echo "== $1"; }

# Mismo cuerpo inválido del antes: 400 desde el Orquestador, sin tocar a nadie más.
peticion() {
  # shellcheck disable=SC2086
  curl -s -o /dev/null -w '%{http_code}' --max-time 5 ${CURL_OPTS:-} --cacert "$CA" \
    -X POST -H 'Content-Type: application/json' -d 'x' "$GATEWAY/api/registro"
}

nombre() {
  if [ "$DEBUG_NS" = "$NS" ]; then echo "$1"; else echo "$1.$NS.svc.cluster.local"; fi
}

ORIGINAL=$(k get deploy orquestador -o jsonpath='{.spec.replicas}')

paso "1. Pods y Services del Orquestador"
{
  k get pods -l app=orquestador -o wide
  echo
  k get svc orquestador orquestador-headless -o wide
} | tee "$SALIDAS/01-pods-y-services.txt"

paso "2. Pod temporal para preguntarle a CoreDNS"
kubectl -n "$DEBUG_NS" delete pod debug --ignore-not-found >/dev/null
kubectl -n "$DEBUG_NS" run debug --image=busybox:1.36 --restart=Never -- sleep 600
kubectl -n "$DEBUG_NS" wait --for=condition=Ready pod/debug --timeout=90s

paso "3. nslookup del Service: una sola IP (la del Service), sin conocer los pods"
kubectl -n "$DEBUG_NS" exec debug -- nslookup "$(nombre orquestador)" 2>&1 \
  | tee "$SALIDAS/03-nslookup-service.txt"

paso "4. Escalar a $REPLICAS réplicas: los endpoints nuevos aparecen solos"
{
  echo "-- antes de escalar"
  k get endpoints orquestador
  k scale deploy orquestador --replicas="$REPLICAS"
  k rollout status deploy orquestador --timeout=180s
  echo "-- después de escalar"
  k get endpoints orquestador
  echo
  k get pods -l app=orquestador -o wide
} 2>&1 | tee "$SALIDAS/04-scale-endpoints.txt"

paso "5. nslookup del headless: una IP por pod listo (lo que usa el Gateway)"
kubectl -n "$DEBUG_NS" exec debug -- nslookup "$(nombre orquestador-headless)" 2>&1 \
  | tee "$SALIDAS/05-nslookup-headless.txt"

paso "6. Borrar una réplica con tráfico entrando por el Gateway"
k get endpointslices -l kubernetes.io/service-name=orquestador -o wide -w \
  > "$SALIDAS/06-endpointslices-watch.txt" 2>&1 &
VIGIA=$!

: > "$SALIDAS/06-peticiones.txt"
(
  while true; do
    echo "$(date +%T.%N | cut -c1-12) $(peticion)" >> "$SALIDAS/06-peticiones.txt"
    sleep 0.2
  done
) &
BUCLE=$!

sleep 5
VICTIMA=$(k get pods -l app=orquestador -o jsonpath='{.items[0].metadata.name}')
echo "Se borra $VICTIMA" | tee "$SALIDAS/06-borrado.txt"
k delete pod "$VICTIMA" --wait=false | tee -a "$SALIDAS/06-borrado.txt"
k rollout status deploy orquestador --timeout=180s | tee -a "$SALIDAS/06-borrado.txt"
sleep 10

kill "$BUCLE" "$VIGIA" 2>/dev/null
wait "$BUCLE" "$VIGIA" 2>/dev/null

{
  echo "Peticiones por código HTTP durante el borrado:"
  awk '{print $2}' "$SALIDAS/06-peticiones.txt" | sort | uniq -c
  echo
  echo "Se espera solo 400 (respuesta del Orquestador): ningún 502, 503, 504 ni 000."
  echo
  k get pods -l app=orquestador -o wide
} | tee "$SALIDAS/06-resumen.txt"

paso "7. Limpieza"
kubectl -n "$DEBUG_NS" delete pod debug --ignore-not-found
k scale deploy orquestador --replicas="$ORIGINAL"
echo "Orquestador de vuelta a $ORIGINAL réplica(s)."

echo
echo "Salidas guardadas en $SALIDAS/"
