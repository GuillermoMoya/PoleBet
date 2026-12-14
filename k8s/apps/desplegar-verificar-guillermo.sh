#!/usr/bin/env bash
# =============================================================================
# P4 - Despliegue y verificacion de la parte de Guillermo: Gateway (T4-04g),
# Pagos y su base (T4-05) y el Hot Spare de Pagos (C1).
#
# Que hace:
#   1. Comprueba los prerrequisitos (cluster, namespace, nodo etiquetado y los
#      Secrets que crea scripts/k8s-secretos.sh). NO los crea: son del equipo.
#   2. Aplica SOLO lo de Guillermo: ConfigMap de Nginx + Gateway + PG Pagos +
#      Pagos (3 replicas, C1) + consumidor.
#   3. Espera a que los pods queden listos.
#   4. Verifica en vivo y GUARDA toda la evidencia en una carpeta con fecha,
#      para contrastar con lo esperado (ver documentation/prototipo4/).
#
# No modifica el cluster salvo: aplicar nuestros manifiestos y, en la prueba del
# C1, borrar un pod de Pagos (el ReplicaSet lo repone). No toca los demas
# servicios del equipo.
#
# USO (desde la raiz del repo):
#   k8s/apps/desplegar-verificar-guillermo.sh
#
# Variables opcionales:
#   KUBECTL     comando de kubectl (por defecto "kubectl"; en el servidor de
#               k3s suele ser KUBECTL="sudo k3s kubectl")
#   NAMESPACE   namespace (por defecto "polebet")
#   SALTAR_C1   si vale "1", no corre la prueba destructiva del Hot Spare
#               (no borra ningun pod); solo despliega y verifica el estado.
# =============================================================================
set -uo pipefail

export MSYS_NO_PATHCONV=1  # Git Bash no debe convertir las rutas /...

# Raiz del repo (este script vive en k8s/apps/).
cd "$(dirname "$0")/../.." || { echo "No pude ubicar la raiz del repo" >&2; exit 1; }

read -ra KC <<<"${KUBECTL:-kubectl}"
NS="${NAMESPACE:-polebet}"
SALTAR_C1="${SALTAR_C1:-0}"

# Carpeta de evidencia con marca de tiempo (fuera de git: va a documentation/).
SELLO="$(date +%Y%m%d-%H%M%S)"
OUT="documentation/prototipo4/evidencia-despliegue/$SELLO"
mkdir -p "$OUT"

# --- utilidades -------------------------------------------------------------
azul()  { printf '\n\033[1;34m== %s ==\033[0m\n' "$*"; }
ok()    { printf '  \033[1;32mOK\033[0m  %s\n' "$*"; }
aviso() { printf '  \033[1;33m!!\033[0m  %s\n' "$*"; }
falla() { printf '\n\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

# kc: ejecuta kubectl y, ademas de mostrarlo, guarda la salida en un archivo.
kc_log() { # kc_log ARCHIVO -- args...
    local archivo="$1"; shift; [[ "$1" == "--" ]] && shift
    "${KC[@]}" "$@" 2>&1 | tee "$OUT/$archivo"
}

# --- 1. Prerrequisitos (los crea/arma el equipo, aqui solo se comprueban) ----
azul "1. Prerrequisitos"

command -v "${KC[0]}" >/dev/null 2>&1 || falla "no se encontro ${KC[*]}. Usa KUBECTL=\"sudo k3s kubectl\" en el servidor."
"${KC[@]}" get namespace "$NS" >/dev/null 2>&1 || \
    falla "no existe el namespace '$NS' o no hay acceso al cluster. Falta: kubectl apply -f k8s/namespace.yaml"
ok "cluster accesible y namespace '$NS' presente"

# Nodo servidor etiquetado (lo hace Tomas, T4-01). Sin la etiqueta, PG Pagos y
# el consumidor (fijados al servidor) quedan Pending.
if "${KC[@]}" get nodes -l polebet/nodo=servidor --no-headers 2>/dev/null | grep -q .; then
    ok "hay un nodo con la etiqueta polebet/nodo=servidor"
else
    aviso "ningun nodo tiene la etiqueta polebet/nodo=servidor. PG Pagos y el consumidor quedaran Pending."
    aviso "El equipo debe correr:  kubectl label node <servidor> polebet/nodo=servidor"
fi

# Secrets que crea scripts/k8s-secretos.sh (William, T4-03). Son del equipo;
# aqui solo se comprueba que existan los que necesita nuestra parte.
faltan=()
for s in gateway-tls pagos-env pagos-consumer-env postgres-pagos; do
    "${KC[@]}" -n "$NS" get secret "$s" >/dev/null 2>&1 || faltan+=("$s")
done
if ((${#faltan[@]})); then
    falla "faltan Secrets: ${faltan[*]}. El equipo debe crearlos con:  scripts/k8s-secretos.sh gateway pagos"
fi
ok "Secrets presentes: gateway-tls, pagos-env, pagos-consumer-env, postgres-pagos"

# --- 2. Desplegar SOLO lo de Guillermo --------------------------------------
azul "2. Desplegando Gateway y Pagos"

# ConfigMap de Nginx del Gateway (se genera desde services/gateway/*.conf).
bash k8s/apps/gateway/configmap-nginx.sh
ok "ConfigMap gateway-nginx aplicado"

"${KC[@]}" -n "$NS" apply -f k8s/apps/pagos/ | sed 's/^/  /'
"${KC[@]}" -n "$NS" apply -f k8s/apps/gateway/ | sed 's/^/  /'
ok "manifiestos de Pagos y Gateway aplicados"

# --- 3. Esperar a que los pods queden listos --------------------------------
azul "3. Esperando a que los pods esten listos (hasta ~3 min)"
# PG Pagos primero (Pagos depende de el); luego Pagos y el Gateway.
"${KC[@]}" -n "$NS" rollout status statefulset/postgres-pagos --timeout=180s 2>&1 | sed 's/^/  /' || aviso "postgres-pagos no quedo listo a tiempo"
"${KC[@]}" -n "$NS" rollout status deploy/pagos --timeout=180s 2>&1 | sed 's/^/  /' || aviso "pagos no quedo listo a tiempo"
"${KC[@]}" -n "$NS" rollout status deploy/gateway --timeout=120s 2>&1 | sed 's/^/  /' || aviso "gateway no quedo listo a tiempo"

# --- 4. Verificacion y evidencia --------------------------------------------
azul "4. Estado general (se guarda en $OUT)"
kc_log "01-pods.txt"      -- -n "$NS" get pods -o wide -l 'app in (gateway,pagos,pagos-consumer,postgres-pagos)'
kc_log "02-servicios.txt" -- -n "$NS" get svc

azul "5. Gateway (T4-04g): exposicion y escenarios S1/S2"
GW="$("${KC[@]}" -n "$NS" get pods -l app=gateway -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
{
    echo "# Service gateway: debe ser el unico LoadBalancer; gateway-interno ClusterIP 8080"
    "${KC[@]}" -n "$NS" get svc gateway gateway-interno
    echo
    echo "# Tipos de Service (solo gateway debe salir del cluster - S2)"
    "${KC[@]}" -n "$NS" get svc -o custom-columns=NOMBRE:.metadata.name,TIPO:.spec.type
    if [[ -n "$GW" ]]; then
        echo
        echo "# /health por el 8080 interno"
        "${KC[@]}" -n "$NS" exec "$GW" -- wget -qO- http://127.0.0.1:8080/health; echo
        echo "# 80 -> 301 a HTTPS (S1)"
        "${KC[@]}" -n "$NS" exec "$GW" -- wget -S -qO /dev/null http://127.0.0.1/algo 2>&1 | grep -iE 'HTTP/|Location' | head -2
        echo "# 443: Server sin version (S2)"
        "${KC[@]}" -n "$NS" exec "$GW" -- wget -S --no-check-certificate -qO /dev/null https://127.0.0.1/health 2>&1 | grep -i 'Server:'
        echo "# resolver y destinos con FQDN del cluster (M1/M2)"
        "${KC[@]}" -n "$NS" exec "$GW" -- nginx -T 2>/dev/null | grep -E 'resolver |set \$[a-z]+ http' | sort -u
    fi
} 2>&1 | tee "$OUT/03-gateway.txt"

azul "6. Pagos + C1: replicas, endpoints, token y usuario"
POD="$("${KC[@]}" -n "$NS" get pods -l app=pagos -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
{
    echo "# 3 replicas de Pagos (C1 Hot Spare)"
    "${KC[@]}" -n "$NS" get pods -o wide -l app=pagos
    echo
    echo "# endpoints del Service pagos (deben ser 3 IPs listas)"
    "${KC[@]}" -n "$NS" get endpointslices -l kubernetes.io/service-name=pagos \
        -o jsonpath='{range .items[*].endpoints[*]}{.addresses[0]}{" ready="}{.conditions.ready}{"\n"}{end}'
    if [[ -n "$POD" ]]; then
        echo
        echo "# /health 200, /internal/* 401 sin token (S4), /docs 404 (S2)"
        "${KC[@]}" -n "$NS" exec "$POD" -- python -c 'import urllib.request,urllib.error
for r in ["/health","/internal/wallets/00000000-0000-0000-0000-000000000000","/docs"]:
    try: print(r,"->",urllib.request.urlopen("http://127.0.0.1:8000"+r).status)
    except urllib.error.HTTPError as e: print(r,"->",e.code)'
        echo "# tokens del pod (solo DESDE_*; S4)"
        "${KC[@]}" -n "$NS" exec "$POD" -- sh -c 'env | grep -oE "^TOKEN_[A-Z_]+" | sort | tr "\n" " "; echo'
        echo "# usuario sin privilegios"
        "${KC[@]}" -n "$NS" exec "$POD" -- id
    fi
} 2>&1 | tee "$OUT/04-pagos.txt"

# --- 7. Prueba del Hot Spare (borra un pod; el ReplicaSet lo repone) ---------
if [[ "$SALTAR_C1" == "1" ]]; then
    azul "7. Prueba del Hot Spare: OMITIDA (SALTAR_C1=1)"
else
    azul "7. C1 Hot Spare: borrar un pod y medir endpoints listos"
    {
        ready() { "${KC[@]}" -n "$NS" get endpointslices -l kubernetes.io/service-name=pagos \
            -o jsonpath='{range .items[*].endpoints[*]}{.conditions.ready}{"\n"}{end}' | grep -c true; }
        echo "endpoints listos ANTES: $(ready)"
        VICTIMA="$("${KC[@]}" -n "$NS" get pods -l app=pagos -o jsonpath='{.items[0].metadata.name}')"
        echo "borrando $VICTIMA ..."
        "${KC[@]}" -n "$NS" delete pod "$VICTIMA" --wait=false
        MIN=99
        for _ in $(seq 1 20); do c=$(ready); ((c<MIN)) && MIN=$c; sleep 1; done
        echo "minimo de endpoints listos DURANTE el borrado: $MIN  (debe ser >=1: las otras replicas siguen atendiendo)"
        sleep 10
        echo "endpoints listos DESPUES (el ReplicaSet repone): $(ready)"
        "${KC[@]}" -n "$NS" get pods -o wide -l app=pagos
    } 2>&1 | tee "$OUT/05-hotspare-c1.txt"
fi

azul "Listo"
echo "Evidencia guardada en: $OUT"
echo "Contrastar con lo esperado en:"
echo "  documentation/prototipo4/gateway-prueba-local.md"
echo "  documentation/prototipo4/c1-hot-spare/README.md (y despues/)"
echo
echo "Nota: /docs da 404 solo con la imagen de Pagos republicada tras el merge;"
echo "con la imagen anterior responde 200 (ver c1-hot-spare/despues/evidencia-pc1-local.md)."
