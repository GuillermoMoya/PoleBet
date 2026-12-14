#!/usr/bin/env bash
# Escenario C4 (P4) - Circuit Breaker en Kubernetes: la misma prueba de
# scripts/correr_c4.sh, pero contra el cluster. Guarda todo en
# documentation/prototipo4/c4-circuit-breaker/<CARPETA>/<fase>/salidas/.
#
# Línea de tiempo (la misma en el antes y el después):
#   0 s    arranca k6 (scripts/c4_circuit_breaker.js) contra el Gateway del cluster
#   20 s   Pagos falla (ver MODO)
#   80 s   Pagos vuelve: se reponen sus réplicas y se espera a que estén listas
#   120 s  termina la carga
#
# MODO=colgado (por defecto): Pagos acepta conexiones pero no responde, como
# el docker pause del Compose. Antes de empezar se crea el pod c4-pagos-colgado
# con la misma imagen de Pagos (ya está en los nodos): abre el 8000 y nunca
# atiende. En el segundo 20 recibe la etiqueta app=pagos, así que el Service y
# la NetworkPolicy de Pagos lo tratan como Pagos, y el Deployment pagos baja a
# 0. No se entra a ningún nodo ni hace falta sudo.
#
# MODO=caido: solo kubectl scale deploy pagos --replicas=0, como dice el
# roadmap. El Service se queda sin endpoints y las llamadas fallan rápido.
#
# Mientras corre, cada segundo cuenta las conexiones abiertas del Gateway al
# Orquestador (peticiones de jugadores en vuelo) y del Orquestador a Pagos,
# con netstat dentro de esos pods. Al final guarda los logs del Orquestador y
# del Motor, y avisa si el log no cuadra con la fase (breaker en el "antes", o
# sin breaker en el "después").
#
# Uso, desde la raíz del repo, con kubectl apuntando al cluster y Docker (k6):
#   BASE_URL=https://<IP_SERVIDOR> scripts/correr_c4_k8s.sh antes    # imágenes sin breaker
#   BASE_URL=https://<IP_SERVIDOR> scripts/correr_c4_k8s.sh despues  # tras publicar las nuevas
#
# Variables:
#   BASE_URL    URL del Gateway del cluster (obligatoria), p. ej. https://100.64.0.10
#   KUBECTL     comando de kubectl (por defecto kubectl; en el servidor de k3s,
#               KUBECTL="sudo kubectl")
#   NAMESPACE   namespace (por defecto polebet)
#   MODO        colgado (por defecto) o caido
#   CARPETA     carpeta dentro de c4-circuit-breaker/ (por defecto k8s; la
#               prueba en un k3s propio va en k8s-local)
#   PAUSA (20), VUELTA (80) y DURACION (120), en segundos
set -euo pipefail

cd "$(dirname "$0")/.."

FASE="${1:-}"
[[ $FASE == antes || $FASE == despues ]] || { echo "Uso: BASE_URL=https://<IP> scripts/correr_c4_k8s.sh antes|despues" >&2; exit 2; }

read -ra KC <<<"${KUBECTL:-kubectl}"
NS="${NAMESPACE:-polebet}"
BASE_URL="${BASE_URL:-}"
MODO="${MODO:-colgado}"
PAUSA="${PAUSA:-20}"
VUELTA="${VUELTA:-80}"
DURACION="${DURACION:-120}"
SALIDAS="documentation/prototipo4/c4-circuit-breaker/${CARPETA:-k8s}/$FASE/salidas"
K6=grafana/k6:1.4.2
COLGADO=c4-pagos-colgado

# falla MENSAJE: termina con un error claro.
falla() { echo "error: $*" >&2; exit 1; }
# k ARGS: kubectl en el namespace de PoleBet.
k() { "${KC[@]}" -n "$NS" "$@"; }
# marca EVENTO: anota el segundo epoch de un evento en la línea de tiempo.
marca() { echo "$(date +%s) $1" >>"$SALIDAS/linea-de-tiempo.txt"; echo "   $(date +%T) $1"; }

[[ -n $BASE_URL ]] || falla "falta BASE_URL, p. ej. BASE_URL=https://<IP_SERVIDOR>"
[[ $MODO == colgado || $MODO == caido ]] || falla "MODO debe ser colgado o caido"
command -v docker >/dev/null || falla "hace falta Docker para correr k6"
k get deploy pagos orquestador motor gateway >/dev/null || falla "no se ven los Deployments en el namespace $NS"

REPLICAS=$(k get deploy pagos -o jsonpath='{.spec.replicas}')
((REPLICAS > 0)) || falla "el Deployment pagos ya está en 0 réplicas; súbelo antes de empezar"
k rollout status deploy/pagos --timeout=60s >/dev/null || falla "Pagos no está listo"

rm -rf "$SALIDAS"
mkdir -p "$SALIDAS"

# Pase lo que pase (Ctrl+C, error), Pagos vuelve a sus réplicas, el pod
# colgado desaparece y los contadores se apagan.
contadores=()
limpiar() {
    for p in "${contadores[@]}"; do kill "$p" 2>/dev/null || true; done
    k delete pod "$COLGADO" --ignore-not-found --wait=false >/dev/null 2>&1 || true
    if [[ $(k get deploy pagos -o jsonpath='{.spec.replicas}' 2>/dev/null) == 0 ]]; then
        k scale deploy pagos --replicas="$REPLICAS" >/dev/null 2>&1 || true
    fi
}
trap limpiar EXIT

# Qué imagen corre cada pod: deja constancia de que el antes y el después
# usan imágenes distintas del Orquestador y del Motor.
{
    echo "# $(date -u +%Y-%m-%dT%H:%M:%SZ)  fase=$FASE  modo=$MODO  replicas_pagos=$REPLICAS"
    k get pods -l 'app in (gateway,orquestador,motor,pagos)' -o wide
    echo
    k get pods -l 'app in (orquestador,motor)' \
        -o custom-columns='POD:.metadata.name,IMAGEN:.status.containerStatuses[0].image,DIGEST:.status.containerStatuses[0].imageID'
} >"$SALIDAS/estado-inicial.txt"

if [[ $MODO == colgado ]]; then
    IMAGEN=$(k get deploy pagos -o jsonpath='{.spec.template.spec.containers[0].image}')
    # Abre el 8000 con una cola grande y nunca llama a accept(): el kernel
    # completa la conexión, pero nadie lee la petición ni responde.
    k apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: $COLGADO
  namespace: $NS
  labels:
    app: $COLGADO
spec:
  automountServiceAccountToken: false
  restartPolicy: Never
  terminationGracePeriodSeconds: 0
  securityContext:
    runAsNonRoot: true
    runAsUser: 10001
  containers:
    - name: colgado
      image: $IMAGEN
      imagePullPolicy: IfNotPresent
      command: ["python", "-c", "import socket, time; s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(('0.0.0.0', 8000)); s.listen(4096); time.sleep(10**9)"]
      # El Service pagos apunta al puerto por nombre (targetPort: http): sin
      # el nombre, el pod no entra a sus endpoints y Pagos se ve caído, no colgado.
      ports:
        - name: http
          containerPort: 8000
      securityContext:
        allowPrivilegeEscalation: false
      resources:
        requests:
          cpu: 10m
          memory: 16Mi
EOF
    k wait --for=condition=Ready "pod/$COLGADO" --timeout=120s >/dev/null || falla "el pod $COLGADO no arrancó"
fi

# contar DEPLOY PUERTO ARCHIVO: cada segundo, dentro de un pod del Deployment,
# escribe "segundo conexiones" hacia ese puerto (ESTABLISHED). El contenedor se
# llama igual que el Deployment; con -c no se entra al sidecar de Linkerd (D2).
contar() {
    # kubectl directo y no la función k: así $! es el PID de kubectl y el kill
    # del final lo apaga (con k, $! sería un subshell y kubectl quedaría vivo).
    "${KC[@]}" -n "$NS" exec "deploy/$1" -c "$1" -- sh -c \
        "while true; do echo \"\$(date +%s) \$(netstat -tn 2>/dev/null | grep ':$2 ' | grep -c ESTABLISHED)\" || exit 0; sleep 1; done" \
        >"$3" 2>&1 &
    contadores+=($!)
}
contar gateway 8081 "$SALIDAS/conexiones-gateway-orquestador.txt"
contar orquestador 8000 "$SALIDAS/conexiones-orquestador-pagos.txt"

inicio=$(date +%s)
desde=$(date -u +%Y-%m-%dT%H:%M:%SZ)
echo "$inicio inicio" >"$SALIDAS/linea-de-tiempo.txt"

echo "== C4 en Kubernetes, $FASE: k6 ${DURACION}s contra $BASE_URL; Pagos falla ($MODO) en ${PAUSA}s y vuelve en ${VUELTA}s"
docker run --rm --network host -u "$(id -u):$(id -g)" \
    -v "$PWD/scripts:/s:ro" -v "$PWD/$SALIDAS:/out" \
    -e BASE_URL="$BASE_URL" -e DURACION="${DURACION}s" \
    "$K6" run --quiet --summary-export=/out/k6-resumen.json --out csv=/out/k6-peticiones.csv.gz \
    /s/c4_circuit_breaker.js >"$SALIDAS/k6-salida.txt" 2>&1 &
k6pid=$!

# esperar_hasta SEGUNDO: duerme hasta ese segundo desde el inicio.
esperar_hasta() { local falta=$((inicio + $1 - $(date +%s))); ((falta > 0)) && sleep "$falta"; return 0; }

esperar_hasta "$PAUSA"
if [[ $MODO == colgado ]]; then
    # Primero entra el pod colgado y después salen los de verdad, para que el
    # Service nunca se quede sin endpoints (eso sería el modo caido).
    k label pod "$COLGADO" app=pagos --overwrite >/dev/null
fi
k scale deploy pagos --replicas=0 >/dev/null
marca pausa

esperar_hasta "$VUELTA"
marca vuelta-pedida
k scale deploy pagos --replicas="$REPLICAS" >/dev/null
k rollout status deploy/pagos --timeout=180s >/dev/null || echo "   (Pagos tardó más de 180 s en volver)"
if [[ $MODO == colgado ]]; then
    k label pod "$COLGADO" app="$COLGADO" --overwrite >/dev/null
    k delete pod "$COLGADO" --wait=false >/dev/null
fi
marca vuelta

wait "$k6pid" || echo "   (k6 terminó con código $?; ver $SALIDAS/k6-salida.txt)"
echo "$(date +%s) fin" >>"$SALIDAS/linea-de-tiempo.txt"
for p in "${contadores[@]}"; do kill "$p" 2>/dev/null || true; done

# El resumen de k6 trae setup_data, que es la cookie de sesión del jugador de
# prueba: no se guarda en el repo.
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d.pop("setup_data", None); json.dump(d, open(p, "w"), indent=2)' \
    "$SALIDAS/k6-resumen.json" 2>/dev/null ||
    docker run --rm -v "$PWD/$SALIDAS:/out" python:3.12-slim python -c 'import json; p="/out/k6-resumen.json"; d=json.load(open(p)); d.pop("setup_data", None); json.dump(d, open(p, "w"), indent=2)'

# Con varias réplicas, --prefix dice de qué pod es cada línea.
k logs -l app=orquestador --prefix --tail=-1 --since-time="$desde" --max-log-requests=10 >"$SALIDAS/log-orquestador.txt" 2>&1 || true
k logs -l app=motor --prefix --tail=-1 --since-time="$desde" --max-log-requests=10 >"$SALIDAS/log-motor.txt" 2>&1 || true
k get pods -l 'app in (orquestador,motor,pagos)' -o wide >"$SALIDAS/estado-final.txt" 2>&1 || true
echo "$MODO" >"$SALIDAS/modo.txt"

echo
echo "Salidas en $SALIDAS:"
ls -1 "$SALIDAS"
echo
cambios=$(grep -h "circuito hacia" "$SALIDAS/log-orquestador.txt" "$SALIDAS/log-motor.txt" || true)
if [[ -n $cambios ]]; then echo "$cambios"; else echo "(ningún cambio de estado de circuito en los logs)"; fi
if [[ $FASE == antes && -n $cambios ]]; then
    echo "OJO: el antes debe correr sin breaker, y estas imágenes ya lo tienen" >&2
elif [[ $FASE == despues && -z $cambios ]]; then
    echo "OJO: no se ve el breaker en los logs; ¿se publicaron las imágenes nuevas y se hizo rollout restart?" >&2
fi
