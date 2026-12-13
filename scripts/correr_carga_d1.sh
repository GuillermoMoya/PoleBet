#!/usr/bin/env bash
# Corre una serie completa de niveles de carga para D1, uno despues del otro,
# revisando y (si hace falta) reiniciando Pagos entre cada nivel, para que un
# problema en un nivel no dañe los siguientes.
#
# Uso (Git Bash, desde la raiz del repo, con el stack arriba):
#   bash scripts/correr_carga_d1.sh <script_k6> <nombre_serie> <nivel1> [nivel2] ...
#
# Ejemplos:
#   bash scripts/correr_carga_d1.sh scripts/carga_d1.js 1-copia 50 100 120 140 160 180 200 300 400 500
#   bash scripts/correr_carga_d1.sh scripts/carga_d1_front.js front-1-copia 50 100 200 300 400 500
#
# Cada resultado queda en resultados/d1/<nombre_serie>/<nivel>.json

set -u

SCRIPT_K6="$1"
SERIE="$2"
shift 2
NIVELES=("$@")

# Servicios a revisar/reiniciar antes de cada nivel (separados por espacio).
# Por defecto solo Pagos (el que mas problemas dio). Para el Front, llama el
# script con SERVICIOS_A_CUIDAR="pagos front" antes del comando.
SERVICIOS_A_CUIDAR="${SERVICIOS_A_CUIDAR:-pagos}"

CARPETA="resultados/d1/${SERIE}"
mkdir -p "$CARPETA"

estado_servicio() {
  docker compose ps "$1" --format json 2>/dev/null | grep -o '"Health":"[a-z]*"' | cut -d'"' -f4
}

asegurar_servicios_sanos() {
  # Reinicia cada servicio de SERVICIOS_A_CUIDAR SIEMPRE antes de cada nivel
  # (el healthcheck de Docker no reacciona lo bastante rapido como para
  # confiar en el, y un servicio casi saturado puede seguir reportando
  # "healthy"). Si un servicio no tiene healthcheck (como el Front), igual se
  # reinicia, solo que no se espera a que reporte salud.
  for SERVICIO in $SERVICIOS_A_CUIDAR; do
    echo "   Reiniciando ${SERVICIO} para arrancar el nivel limpio..."
    docker compose restart "$SERVICIO" > /dev/null
    local salud
    local tiene_salud="no"
    for _ in $(seq 1 15); do
      sleep 3
      salud="$(estado_servicio "$SERVICIO")"
      if [ -n "$salud" ]; then tiene_salud="si"; fi
      if [ "$salud" = "healthy" ]; then
        echo "   ${SERVICIO} healthy."
        break
      fi
      if [ "$tiene_salud" = "no" ] && [ -z "$salud" ]; then
        # Sin healthcheck definido (ej. el Front): no hay forma de confirmar
        # que ya esta listo, asi que le damos un respiro fijo antes de seguir.
        echo "   ${SERVICIO} no tiene healthcheck; esperando 8s a que termine de arrancar..."
        sleep 8
        break
      fi
    done
    if [ "$tiene_salud" = "si" ] && [ "$salud" != "healthy" ]; then
      echo "   !! ${SERVICIO} no llego a 'healthy' tras 45s (sigue '${salud}'). Sigo de todas formas."
    fi
  done
}

echo "== Serie: ${SERIE} (script: ${SCRIPT_K6}) =="
echo "Niveles a correr: ${NIVELES[*]}"
echo

for VUS in "${NIVELES[@]}"; do
  echo "--- Revisando/reiniciando servicios (${SERVICIOS_A_CUIDAR}) antes de VUS=${VUS} ---"
  asegurar_servicios_sanos

  ARCHIVO="${CARPETA}/${VUS}.json"
  echo "--- VUS=${VUS} -> ${ARCHIVO} ---"
  VUS="$VUS" DURATION="${DURATION:-30s}" k6 run \
    --insecure-skip-tls-verify \
    --summary-export="$ARCHIVO" \
    "$SCRIPT_K6"
  ESTADO=$?
  if [ $ESTADO -ne 0 ]; then
    echo "!! VUS=${VUS} fallo (codigo ${ESTADO})."
  fi
  echo "Esperando 10s antes del siguiente nivel..."
  sleep 10
done

echo
echo "Listo. Resultados en ${CARPETA}/*.json"
echo "Corre: node scripts/resumen_carga_d1.mjs   para ver la tabla comparativa."
