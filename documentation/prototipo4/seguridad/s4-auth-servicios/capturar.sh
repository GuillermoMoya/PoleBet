#!/usr/bin/env bash
# Seguridad S4 - Autenticación entre servicios en Kubernetes (T4-13.4).
# Repite contra el cluster las pruebas del "después" del escenario 4 del P3
# (documentation/prototipo3/escenario-4-auth-servicios/despues/capturar-despues.sh),
# con los mismos números, y agrega las que solo tienen sentido en Kubernetes.
#
# Se corre desde la raíz del repo, con kubectl apuntando al cluster:
#   BASE_URL=https://<IP_SERVIDOR> \
#     bash documentation/prototipo4/seguridad/s4-auth-servicios/capturar.sh <salidas> [filtro]
# <salidas> es la carpeta del punto de control, p. ej.
# documentation/prototipo4/seguridad/s4-auth-servicios/salidas/pc1.
# Con [filtro] (regex sobre el nombre) solo repite esas pruebas, p. ej. '^2[6-9]-'.
#
# Variables:
#   BASE_URL    URL del Gateway del cluster (obligatoria)
#   KUBECTL     comando de kubectl (por defecto kubectl; en el servidor, KUBECTL="sudo kubectl")
#   NAMESPACE   namespace (por defecto polebet)
#   CA          CA del Gateway (por defecto services/gateway/certs/ca.crt)
#   GATEWAY_IP  para cuando el certificado del Gateway no trae la IP del servidor,
#               solo nombres (localhost, gateway): se pone BASE_URL=https://gateway y
#               GATEWAY_IP=<IP_SERVIDOR>, y curl resuelve ese nombre a esa IP
#               (--resolve). Así el certificado se sigue verificando, sin -k.
# Necesita curl, python3 y openssl (3.x) en la máquina donde se corre.
#
# Cada prueba guarda en <salidas>/NN-nombre.txt el comando exacto ($ ...) y lo
# que respondió. En los comandos, "kx <servicio> ..." es
# "kubectl -n polebet exec deploy/<servicio> -c <servicio> -- ...".
# Ojo: R3 hace una compra real a nombre de la víctima, y la prueba 16 espera 61 s.
set -u
SALIDA="${1:-}"
SOLO="${2:-.}"
[[ -n $SALIDA ]] || { echo "Uso: BASE_URL=https://<IP> capturar.sh <carpeta-de-salidas> [filtro]" >&2; exit 2; }
[[ -n ${BASE_URL:-} ]] || { echo "error: falta BASE_URL, p. ej. BASE_URL=https://<IP_SERVIDOR>" >&2; exit 2; }
mkdir -p "$SALIDA"
# Una corrida completa empieza el resumen de cero; con filtro solo reemplaza
# las líneas de las pruebas que repite.
[[ $SOLO == . ]] && : >"$SALIDA/resumen.txt"
touch "$SALIDA/resumen.txt"

# Variables que usan los comandos (se exportan para que las vea bash -c).
export BASE_URL KUBECTL="${KUBECTL:-kubectl}" NS="${NAMESPACE:-polebet}"
export CA="${CA:-services/gateway/certs/ca.crt}"
export H=documentation/prototipo3/escenario-4-auth-servicios/despues/herramientas_jwt.py
if [[ -n ${GATEWAY_IP:-} ]]; then
  # Solo el curl de esta máquina: el de "kx gateway curl" corre dentro del pod.
  RESOLVER="$(sed -E 's#^https?://([^/:]+).*#\1#' <<<"$BASE_URL"):443:$GATEWAY_IP"
  curl() { command curl --resolve "$RESOLVER" "$@"; }
  export RESOLVER
  export -f curl
  echo "curl resuelve $RESOLVER"
fi
TMP=$(mktemp -d)
export JAR_V="$TMP/victima.jar" JAR_A="$TMP/atacante.jar" TMP
trap 'rm -rf "$TMP"' EXIT

# k ARGS: kubectl en el namespace de PoleBet.
k() { local kc; read -ra kc <<<"$KUBECTL"; "${kc[@]}" -n "$NS" "$@"; }
# kx SERVICIO COMANDO...: ejecuta un comando dentro del contenedor del
# servicio (se llama igual que su Deployment; -c evita el sidecar de Linkerd).
kx() { k exec "deploy/$1" -c "$1" -- "${@:2}"; }
# cookie_de JAR: la cookie de sesión guardada en un cookie jar de curl.
cookie_de() { awk '$6 == "session" { print $7 }' "$1"; }
# token_de JAR: la identidad firmada que Usuarios entrega para esa cookie. Se
# pide desde el Gateway, igual que su auth_request: es el token que viaja de
# verdad por la red interna (el que un atacante podría copiar).
token_de() {
  kx gateway curl -s -D - -o /dev/null -H "Cookie: session=$(cookie_de "$1")" \
    http://usuarios:8001/internal/auth | tr -d '\r' | awk -F': ' 'tolower($1) == "x-user-token" { print $2 }'
}
export -f k kx cookie_de token_de

# cap NOMBRE < comando: ejecuta el comando (leído de la entrada) y guarda
# comando + salida.
cap() {
  local nombre="$1" cmd
  local salida resultado
  cmd=$(cat)
  [[ "$nombre" =~ $SOLO ]] || return 0
  # kubectl exec a veces avisa "Unknown stream id" por stderr; no es parte de
  # la respuesta.
  salida=$(bash -c "$cmd" 2>&1 | grep -v 'Unknown stream id')
  printf '$ %s\n%s\n\n' "$cmd" "$salida" >"$SALIDA/$nombre.txt"
  # Para el resumen: los códigos HTTP y las conexiones rechazadas de la respuesta.
  resultado=$(grep -oE 'HTTP/1\.1 [0-9]{3}|HTTP [0-9]{3}|^TOKEN_[A-Z_]+ +[0-9]{3} |sin conexion|Connection refused|timed out' <<<"$salida" |
    sed -E 's/^TOKEN_[A-Z_]+ +//; s/ $//' | tr '\n' ' ')
  sed -i "/^$nombre /d" "$SALIDA/resumen.txt"
  printf '%-44s %s\n' "$nombre" "${resultado:-(ver archivo)}" >>"$SALIDA/resumen.txt"
  echo "== $nombre"; cat "$SALIDA/$nombre.txt"
}

# entrar EMAIL CLAVE JAR: registra al jugador si no existe (201 o 409) e
# inicia sesión, guardando la cookie en JAR.
entrar() {
  curl -s --cacert "$CA" -o /dev/null "$BASE_URL/api/registro" -H 'Content-Type: application/json' \
    -d "{\"nombre\":\"Jugador S4\",\"email\":\"$1\",\"contrasena\":\"$2\"}"
  curl -s --cacert "$CA" -c "$3" -o /dev/null -w '%{http_code}' "$BASE_URL/api/auth/login" \
    -H 'Content-Type: application/json' -d "{\"email\":\"$1\",\"password\":\"$2\"}"
}

# Antes de empezar: se llega al cluster y al Gateway.
kx gateway true || { echo "error: no se puede entrar al pod del Gateway con: $KUBECTL -n $NS exec" >&2; exit 1; }
[[ $(entrar e4.victima@polebet.co Clave-e4-victima-123 "$JAR_V") == 200 ]] ||
  { echo "error: no se pudo iniciar sesión por $BASE_URL (¿CA o IP en el certificado?)" >&2; exit 1; }
[[ $(entrar e4.atacante@polebet.co Clave-e4-atacante-123 "$JAR_A") == 200 ]] ||
  { echo "error: no se pudo iniciar sesión con el atacante" >&2; exit 1; }
# El id de la víctima sale del "sub" de su propia identidad firmada: en el
# cluster no es el mismo que en el compose del P3.
VICTIMA=$(python3 -I -c 'import base64, json, sys; p = sys.argv[1].split(".")[1]; print(json.loads(base64.urlsafe_b64decode(p + "=" * (-len(p) % 4)))["sub"])' "$(token_de "$JAR_V")") ||
  { echo "error: no se pudo leer el id de la víctima" >&2; exit 1; }
export VICTIMA
echo "víctima: $VICTIMA"

# ---------------------------------------------------------------------------
# A. Llamadas directas sin token: los mismos ataques del P3
# ---------------------------------------------------------------------------
cap 01-gateway-publico-borra-cabecera <<'CMD'
curl -s -o /dev/null -w 'HTTP %{http_code}\n' --cacert $CA -H "X-User-Id: $VICTIMA" -H "X-User-Rol: player" $BASE_URL/api/billetera
CMD

cap 02-gateway-sin-cabecera <<'CMD'
kx gateway curl -s -w '\nHTTP %{http_code}\n' http://orquestador:8081/billetera
CMD

cap 03-gateway-suplanta-billetera <<'CMD'
kx gateway curl -s -w '\nHTTP %{http_code}\n' -H "X-User-Id: $VICTIMA" -H "X-User-Rol: player" http://orquestador:8081/billetera
CMD

cap 04-gateway-suplanta-pagina <<'CMD'
kx gateway curl -s -w '\nHTTP %{http_code}\n' -H "X-User-Id: $VICTIMA" -H "X-User-Rol: player" http://orquestador:8081/pagina-usuario
CMD

cap 05-gateway-suplanta-compra <<'CMD'
kx gateway curl -s -w '\nHTTP %{http_code}\n' -X POST -H 'Content-Type: application/json' -H 'Idempotency-Key: s4-ataque-2' -H "X-User-Id: $VICTIMA" -H "X-User-Rol: player" -d '{"monto_cop":5000}' http://orquestador:8081/billetera/compras
CMD

cap 06-pagos-suplanta-billetera <<'CMD'
kx pagos python -c "import http.client as h
try:
    c = h.HTTPConnection('orquestador', 8081, timeout=5); c.request('GET', '/billetera', headers={'X-User-Id': '$VICTIMA', 'X-User-Rol': 'player'}); r = c.getresponse(); print(r.status, r.read().decode())
except OSError as e:
    print('sin conexion:', repr(e))"
CMD

# 07, 08 y 17 van sin Origin: el Motor revisa el origen antes que la
# identidad, y con un origen que no está en ALLOWED_ORIGINS respondería 403 sin
# llegar a mirar el token. Sin Origin, lo único que decide es la autenticación.
cap 07-ws-motor-sin-cabecera <<'CMD'
kx gateway curl -s -i --max-time 3 -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' http://motor:8080/ws | head -1
CMD

cap 08-ws-motor-suplanta <<'CMD'
kx gateway curl -s -i --max-time 3 -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' -H "X-User-Id: $VICTIMA" http://motor:8080/ws | head -1
CMD

cap 09-jwt-secret-solo-en-usuarios <<'CMD'
for s in usuarios motor; do printf '%-10s ' $s; kx $s sh -c 'if [ -n "$JWT_SECRET" ]; then printf %s "$JWT_SECRET" | sha256sum; else echo "(no tiene JWT_SECRET)"; fi'; done
CMD

cap 10-cookie-fabricada-con-secreto-del-motor <<'CMD'
SECRETO=$(kx motor printenv JWT_SECRET 2>/dev/null); echo "secreto sacado del motor: '${SECRETO}'"; COOKIE=$(python3 -I -c "import base64,hmac,hashlib,json,sys,time; b=lambda d: base64.urlsafe_b64encode(d).rstrip(b'=').decode(); h=b(json.dumps({'alg':'HS256','typ':'JWT'}).encode()); p=b(json.dumps({'sub':'$VICTIMA','rol':'player','iat':int(time.time()),'exp':int(time.time())+3600}).encode()); s=b(hmac.new(sys.argv[1].encode(), (h+'.'+p).encode(), hashlib.sha256).digest()); print(h+'.'+p+'.'+s)" "$SECRETO"); curl -s -w '\nHTTP %{http_code}\n' --cacert $CA -b "session=$COOKIE" $BASE_URL/api/billetera
CMD

# ---------------------------------------------------------------------------
# B. Dónde está cada llave
# ---------------------------------------------------------------------------
cap 11-donde-esta-cada-llave <<'CMD'
for s in usuarios orquestador motor gateway pagos; do echo "--- $s"; kx $s sh -c 'ls /run/secrets/ 2>/dev/null | sed "s/^/privada: \/run\/secrets\//"; ls /etc/polebet/ 2>/dev/null | sed "s/^/publica: \/etc\/polebet\//"; true'; done
CMD

cap 11k-que-monta-cada-deployment <<'CMD'
k get deploy -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{"  envFrom:     "}{.spec.template.spec.containers[*].envFrom[*].secretRef.name}{"\n"}{"  Secrets:     "}{.spec.template.spec.volumes[*].secret.secretName}{"\n"}{"  ConfigMaps:  "}{.spec.template.spec.volumes[*].configMap.name}{"\n"}{end}'
CMD

# ---------------------------------------------------------------------------
# C. Ataques contra la firma (con un token real)
# ---------------------------------------------------------------------------
cap 12-token-propio-con-sub-cambiado <<'CMD'
PROPIO=$(token_de "$JAR_A"); echo "--- con su propio token, el atacante ve SU billetera:"; kx gateway curl -s -w '  HTTP %{http_code}\n' -H "X-User-Token: $PROPIO" http://orquestador:8081/billetera; echo "--- el mismo token con el sub de la victima:"; ALTERADO=$(python3 -I $H cambiar-sub "$PROPIO" $VICTIMA); kx gateway curl -s -w '  HTTP %{http_code}\n' -H "X-User-Token: $ALTERADO" http://orquestador:8081/billetera
CMD

cap 13-token-firmado-con-otra-llave <<'CMD'
openssl genpkey -algorithm ed25519 -out "$TMP/atacante.key"; CUERPO=$(python3 -I $H cuerpo $VICTIMA); printf %s "$CUERPO" > "$TMP/cuerpo"; FIRMA=$(openssl pkeyutl -sign -inkey "$TMP/atacante.key" -rawin -in "$TMP/cuerpo" | python3 -I $H b64url); echo "token del atacante: $CUERPO.$FIRMA" | cut -c1-110; kx gateway curl -s -w '\nHTTP %{http_code}\n' -H "X-User-Token: $CUERPO.$FIRMA" http://orquestador:8081/billetera
CMD

cap 14-token-sin-firma-alg-none <<'CMD'
kx gateway curl -s -w '\nHTTP %{http_code}\n' -H "X-User-Token: $(python3 -I $H none $VICTIMA)" http://orquestador:8081/billetera
CMD

cap 15-token-hs256-con-secreto <<'CMD'
SECRETO=$(kx usuarios printenv JWT_SECRET); kx gateway curl -s -w '\nHTTP %{http_code}\n' -H "X-User-Token: $(python3 -I $H hs256 $VICTIMA "$SECRETO")" http://orquestador:8081/billetera
CMD

cap 16-token-real-reusado-despues-de-61s <<'CMD'
COPIADO=$(token_de "$JAR_V"); echo "--- recien copiado:"; kx gateway curl -s -w '  HTTP %{http_code}\n' -H "X-User-Token: $COPIADO" http://orquestador:8081/billetera; sleep 61; echo "--- 61 s despues:"; kx gateway curl -s -w '  HTTP %{http_code}\n' -H "X-User-Token: $COPIADO" http://orquestador:8081/billetera
CMD

cap 17-ws-motor-token-alterado <<'CMD'
ALTERADO=$(python3 -I $H cambiar-sub "$(token_de "$JAR_A")" $VICTIMA); kx gateway curl -s -i --max-time 3 -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' -H "X-User-Token: $ALTERADO" http://motor:8080/ws | head -1
CMD

# ---------------------------------------------------------------------------
# D. Tokens de servicio: uno por par llamador -> destino
# Los tokens se muestran solo como los primeros 12 caracteres de su sha256.
# 19 a 22 son enlaces que la NetworkPolicy (S3) ya no deja abrir: se ven como
# "sin conexion"/timeout, antes de llegar a pedir el token.
# ---------------------------------------------------------------------------
cap 18-que-token-tiene-cada-contenedor <<'CMD'
for s in orquestador usuarios pagos pagos-consumer motor; do echo "--- $s"; kx $s sh -c 'env | grep -E "^(TOKEN_|INTERNAL_API_TOKEN)" | sort | while IFS="=" read -r n v; do printf "  %-24s sha256=%s\n" "$n" "$(printf %s "$v" | sha256sum | cut -c1-12)"; done; env | grep -qE "^(TOKEN_|INTERNAL_API_TOKEN)" || echo "  (ningun token de servicio)"'; done
CMD

cap 19-motor-llama-usuarios <<'CMD'
for v in TOKEN_DESDE_ORQUESTADOR TOKEN_HACIA_PAGOS; do printf '%-24s ' $v; echo "$(kx motor sh -c "wget -T 5 -qO- --header \"X-Internal-Service-Token: \$$v\" http://usuarios:8001/internal/users/$VICTIMA 2>&1")"; done
CMD

cap 20-pagos-llama-usuarios <<'CMD'
kx pagos python -c "import os, http.client as h
for v in ('TOKEN_DESDE_ORQUESTADOR', 'TOKEN_DESDE_MOTOR'):
    try:
        c = h.HTTPConnection('usuarios', 8001, timeout=5); c.request('GET', '/internal/users/$VICTIMA', headers={'X-Internal-Service-Token': os.environ[v]}); r = c.getresponse(); print(f'{v:<24}', r.status, r.read().decode())
    except OSError as e:
        print(f'{v:<24}', 'sin conexion:', repr(e))"
CMD

cap 21-pagos-llama-motor <<'CMD'
kx pagos python -c "import os, http.client as h
for v in ('TOKEN_DESDE_ORQUESTADOR', 'TOKEN_DESDE_MOTOR'):
    try:
        c = h.HTTPConnection('motor', 8080, timeout=5); c.request('GET', '/internal/posiciones', headers={'X-Internal-Service-Token': os.environ[v]}); r = c.getresponse(); print(f'{v:<24}', r.status, r.read().decode().strip())
    except OSError as e:
        print(f'{v:<24}', 'sin conexion:', repr(e))"
CMD

cap 22-usuarios-llama-pagos <<'CMD'
kx usuarios python -c "import os, http.client as h
try:
    c = h.HTTPConnection('pagos', 8000, timeout=5); c.request('GET', '/internal/wallets/$VICTIMA', headers={'X-Internal-Service-Token': os.environ['TOKEN_DESDE_ORQUESTADOR']}); r = c.getresponse(); print('TOKEN_DESDE_ORQUESTADOR ', r.status, r.read().decode())
except OSError as e:
    print('TOKEN_DESDE_ORQUESTADOR ', 'sin conexion:', repr(e))"
CMD

cap 23-orquestador-token-de-otro-destino <<'CMD'
for v in TOKEN_HACIA_PAGOS TOKEN_HACIA_MOTOR TOKEN_HACIA_USUARIOS; do printf '%-21s -> usuarios  ' $v; echo "$(kx orquestador sh -c "wget -T 5 -qO- --header \"X-Internal-Service-Token: \$$v\" http://usuarios:8001/internal/users/$VICTIMA 2>&1")"; done
CMD

cap 24-llamadas-legitimas <<'CMD'
echo "--- Motor -> Pagos con TOKEN_HACIA_PAGOS:"; kx motor sh -c 'wget -T 5 -qO- --header "X-Internal-Service-Token: $TOKEN_HACIA_PAGOS" http://pagos:8000/internal/wallets/'$VICTIMA; echo; echo "--- Orquestador -> Pagos con TOKEN_HACIA_PAGOS:"; kx orquestador sh -c 'wget -T 5 -qO- --header "X-Internal-Service-Token: $TOKEN_HACIA_PAGOS" http://pagos:8000/internal/wallets/'$VICTIMA; echo; echo "--- Orquestador -> Motor (GET /internal/dinamica-actual):"; for v in TOKEN_HACIA_PAGOS TOKEN_HACIA_MOTOR; do printf '  con %-18s ' $v; echo "$(kx orquestador sh -c "wget -T 5 -qO- --header \"X-Internal-Service-Token: \$$v\" http://motor:8080/internal/dinamica-actual 2>&1")"; done
CMD

# En el P3, la 25 arrancaba el Orquestador con dos tokens iguales. En el
# cluster lo que importa es que los Secrets los traigan distintos y en pareja:
# cada token del llamador es igual al del destino, y distinto de los demás.
cap 25-tokens-de-servicio-en-los-secrets <<'CMD'
for par in "orquestador-env/TOKEN_HACIA_USUARIOS usuarios-env/TOKEN_DESDE_ORQUESTADOR" "orquestador-env/TOKEN_HACIA_PAGOS pagos-env/TOKEN_DESDE_ORQUESTADOR" "orquestador-env/TOKEN_HACIA_MOTOR motor-env/TOKEN_DESDE_ORQUESTADOR" "motor-env/TOKEN_HACIA_PAGOS pagos-env/TOKEN_DESDE_MOTOR"; do for sl in $par; do printf '  %-40s sha256=%s\n' "$sl" "$(k get secret "${sl%/*}" -o jsonpath="{.data.${sl#*/}}" | base64 -d | sha256sum | cut -c1-12)"; done; echo; done; echo "--- llaves de cada Secret *-env (sin valores):"; for s in $(k get secret -o name | grep -- '-env$'); do printf '  %-32s %s\n' "${s#secret/}" "$(k get "$s" -o go-template='{{range $k, $v := .data}}{{$k}} {{end}}')"; done
CMD

# ---------------------------------------------------------------------------
# E. Rutas internas sin ningún token, desde los enlaces que la NetworkPolicy
# sí deja abrir (son las que prueban el S4 por sí solo)
# ---------------------------------------------------------------------------
cap 26-gateway-llama-usuarios-interno <<'CMD'
kx gateway curl -s -w '\nHTTP %{http_code}\n' http://usuarios:8001/internal/users/$VICTIMA
CMD

cap 27-gateway-llama-motor-interno <<'CMD'
kx gateway curl -s -w '\nHTTP %{http_code}\n' http://motor:8080/internal/posiciones
CMD

cap 28-motor-llama-pagos-sin-token <<'CMD'
kx motor sh -c "wget -T 5 -qO- http://pagos:8000/internal/wallets/$VICTIMA 2>&1"
CMD

cap 29-orquestador-llama-pagos-sin-token <<'CMD'
kx orquestador sh -c "wget -T 5 -qO- http://pagos:8000/internal/wallets/$VICTIMA 2>&1"
CMD

# ---------------------------------------------------------------------------
# R. Regresión: la app sigue funcionando por el Gateway
# ---------------------------------------------------------------------------
cap R1-login <<'CMD'
curl -s -w '\nHTTP %{http_code}\n' --cacert $CA -c "$JAR_V" $BASE_URL/api/auth/login -H 'Content-Type: application/json' -d '{"email":"e4.victima@polebet.co","password":"Clave-e4-victima-123"}'
CMD

cap R2-billetera <<'CMD'
curl -s -w '\nHTTP %{http_code}\n' --cacert $CA -b "$JAR_V" $BASE_URL/api/billetera
CMD

cap R3-compra <<'CMD'
curl -s -w '\nHTTP %{http_code}\n' --cacert $CA -b "$JAR_V" $BASE_URL/api/billetera/compras -H 'Content-Type: application/json' -H "Idempotency-Key: s4-regresion-$(date +%s)" -d '{"monto_cop":10000}'
CMD

cap R4-pagina-usuario <<'CMD'
curl -s -o /dev/null -w 'HTTP %{http_code}\n' --cacert $CA -b "$JAR_V" $BASE_URL/api/pagina-usuario
CMD

cap R5-apuesta-pasa-la-autenticacion <<'CMD'
curl -s -w '\nHTTP %{http_code}\n' --cacert $CA -b "$JAR_V" $BASE_URL/api/apuestas -H 'Content-Type: application/json' -H "Idempotency-Key: s4-apuesta-$(date +%s)" -d '{"mercado_id":"0f8a6121-807b-5ef8-b1a9-b3651c545099","opcion":"LEC","monto":5}'
CMD

cap R6-websocket-por-el-gateway <<'CMD'
curl -s -i --max-time 3 --cacert $CA -b "$JAR_V" -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' -H "Origin: $BASE_URL" $BASE_URL/api/ws | head -1; sleep 1; k logs deploy/motor -c motor --since=1m | grep "cliente WS" | tail -2
CMD

cap R7-admin-por-el-gateway <<'CMD'
set -a; . ./.env; set +a; TOKEN=$(curl -s --cacert $CA $BASE_URL/api/admin/login -H 'Content-Type: application/json' -d "{\"email\":\"$ADMIN_EMAIL\",\"password\":\"$ADMIN_PASSWORD\"}" | python3 -I -c "import json,sys; print(json.load(sys.stdin)['token'])"); curl -s -o /dev/null -w 'GET /api/admin/carreras -> HTTP %{http_code}\n' --cacert $CA -H "Authorization: Bearer $TOKEN" $BASE_URL/api/admin/carreras
CMD

cap R8-registro-publico <<'CMD'
curl -s -w '\nHTTP %{http_code}\n' --cacert $CA $BASE_URL/api/registro -H 'Content-Type: application/json' -d "{\"nombre\":\"S4 regresion\",\"email\":\"s4.regresion.$(date +%s)@polebet.co\",\"contrasena\":\"Clave-s4-regresion-123\"}"
CMD

sort -o "$SALIDA/resumen.txt" "$SALIDA/resumen.txt"
echo; echo "== resumen ($SALIDA/resumen.txt)"; cat "$SALIDA/resumen.txt"
