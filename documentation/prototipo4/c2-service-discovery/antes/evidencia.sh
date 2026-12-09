#!/usr/bin/env bash
# C2 Service Discovery — evidencia ANTES, en Docker Compose.
#
# Corre los comandos de antes/README.md y guarda cada salida en
# antes/salidas/. Deja el sistema como estaba (vuelve a arrancar el Orquestador).
#
# Requisitos: el sistema arriba con `docker compose up -d` y los certificados del
# Gateway generados (scripts/generar-certs.sh).
#
# Uso, desde la raíz del repo (en Windows, con Git Bash):
#   documentation/prototipo4/c2-service-discovery/antes/evidencia.sh
#
# Variables opcionales:
#   GATEWAY     URL del Gateway                (por defecto https://localhost)
#   CURL_OPTS   opciones extra para curl; en el curl de Windows (schannel) hace
#               falta CURL_OPTS=--ssl-no-revoke
set -uo pipefail

cd "$(dirname "$0")/../../../.."

GATEWAY="${GATEWAY:-https://localhost}"
CA="services/gateway/certs/ca.crt"
SALIDAS="documentation/prototipo4/c2-service-discovery/antes/salidas"
mkdir -p "$SALIDAS"

# POST /api/registro con un cuerpo que no es JSON: el Orquestador lo rechaza con
# 400 sin llamar a Usuarios ni a Pagos. Así cada petición solo prueba el camino
# Gateway -> Orquestador, y no crea cuentas.
peticion() {
  # shellcheck disable=SC2086
  curl -s -o /dev/null -w '%{http_code}' ${CURL_OPTS:-} --cacert "$CA" \
    -X POST -H 'Content-Type: application/json' -d 'x' "$GATEWAY/api/registro"
}

paso() { echo; echo "== $1"; }

paso "1. Contenedores (todo en un host, un contenedor por servicio)"
docker compose ps | tee "$SALIDAS/01-compose-ps.txt"

paso "2. Intentar dos réplicas del Orquestador"
docker compose up -d --no-deps --scale orquestador=2 orquestador 2>&1 \
  | tee "$SALIDAS/02-scale-orquestador.txt"
echo "(se espera un error por container_name fijo: arqui_orquestador)"

paso "3. Petición con el Orquestador arriba"
{ echo "HTTP $(peticion)  (se espera 400: respondió el Orquestador)"; } | tee "$SALIDAS/03-peticion-arriba.txt"

paso "4. Detener el Orquestador y repetir la petición"
docker stop arqui_orquestador | tee "$SALIDAS/04-stop.txt"
{
  for i in 1 2 3 4 5; do
    echo "intento $i: HTTP $(peticion)"
    sleep 1
  done
  echo "(se espera 502: el Gateway sigue mandando al contenedor caído)"
} | tee "$SALIDAS/05-peticiones-caido.txt"
docker compose ps orquestador | tee -a "$SALIDAS/05-peticiones-caido.txt"

paso "5. Volver a arrancar el Orquestador (manual: nada lo hace solo)"
docker start arqui_orquestador | tee "$SALIDAS/06-start.txt"
for _ in $(seq 1 30); do
  [ "$(peticion)" = "400" ] && break
  sleep 1
done
{ echo "HTTP $(peticion)  (vuelve a 400 solo después de arrancarlo a mano)"; } | tee -a "$SALIDAS/06-start.txt"

echo
echo "Salidas guardadas en $SALIDAS/"
