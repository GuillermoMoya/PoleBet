#!/usr/bin/env bash
# S1 Secure Channel - DESPUES - pruebas 1 a 5 en el cluster, con diagnostico
cd ~/polebets || exit 1

IP_SERVIDOR=${IP_SERVIDOR:-100.77.200.64}        # IP Tailscale de Tomás
CA=services/gateway/certs/ca.crt                 # CA local del equipo
CURL=curl
C="$CURL --ssl-no-revoke --cacert $CA"           # curl que verifica con nuestra CA
FALLAS=0
ok()  { echo "  [OK]    $*"; }
mal() { echo "  [FALLA] $*"; FALLAS=$((FALLAS+1)); }

echo "=== S1 Secure Channel | DESPUES | ${PC:-PC1} | $(date '+%F %T') ==="

# ================= PRE =================
echo; echo "=== Prerrequisitos ==="
kubectl get nodes >/dev/null 2>&1 && ok "Acceso al cluster" || { mal "Sin acceso al cluster: revisa KUBECONFIG"; exit 1; }
[ -f "$CA" ] && ok "CA local: $(openssl x509 -in $CA -noout -subject -enddate | tr '\n' ' ')" || { mal "No existe $CA"; exit 1; }
GW=$(kubectl -n polebet get pod -l app=gateway -o jsonpath='{.items[0].metadata.name}')
echo "  GW=$GW"
echo "  IPs del Service gateway: $(kubectl -n polebet get svc gateway -o jsonpath='{.status.loadBalancer.ingress[*].ip}')"

# ================= PRUEBA 1 =================
echo; echo "=== Prueba 1: el certificado lleva la IP del servidor y es el que sirve el Gateway ==="
kubectl -n polebet get secret gateway-tls -o jsonpath='{.data.polebet\.crt}' | base64 -d > /tmp/polebet.crt
openssl x509 -in /tmp/polebet.crt -noout -ext subjectAltName
SAN=$(openssl x509 -in /tmp/polebet.crt -noout -ext subjectAltName)
echo "$SAN" | grep -q "IP Address:$IP_SERVIDOR" && ok "SAN incluye $IP_SERVIDOR" || mal "SAN sin $IP_SERVIDOR -> Tomás: CERT_IPS=\"$IP_SERVIDOR\" scripts/generar-certs.sh --forzar"
echo "$SAN" | grep -q "gateway.polebet.svc.cluster.local" && ok "SAN incluye gateway.polebet.svc.cluster.local" || mal "SAN sin el DNS del cluster -> certificado generado antes del PR #62"
H1=$(openssl x509 -in /tmp/polebet.crt -noout -fingerprint -sha256); echo "  Secret: $H1"
H2=$(openssl s_client -connect $IP_SERVIDOR:443 </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256); echo "  Vivo:   $H2"
[ -n "$H2" ] && [ "$H1" = "$H2" ] && ok "El Gateway sirve el certificado del Secret" || mal "Huellas distintas -> Tomás: kubectl -n polebet rollout restart deploy/gateway"
openssl verify -CAfile $CA /tmp/polebet.crt >/dev/null 2>&1 && ok "Tu ca.crt firmó ese certificado" || mal "Tu ca.crt NO es la que firmó el certificado -> pídele a Tomás el ca.crt nuevo"

# ================= PRUEBA 2 =================
echo; echo "=== Prueba 2: HTTP redirige a HTTPS y el canal es TLS 1.3 verificado ==="
R=$($CURL -sI http://$IP_SERVIDOR/login | grep -iE '^HTTP|^location' | tr -d '\r'); echo "$R"
echo "$R" | grep -q ' 301' && echo "$R" | grep -qi 'location: https://' && ok "HTTP -> HTTPS" || mal "No redirige a HTTPS"
T=$(openssl s_client -connect $IP_SERVIDOR:443 -CAfile $CA -verify_ip $IP_SERVIDOR </dev/null 2>/dev/null | grep -E 'Cipher is|Verify return' | head -2); echo "$T"
echo "$T" | grep -q 'TLSv1.3' && ok "TLS 1.3" || mal "No es TLS 1.3"
echo "$T" | grep -q 'return code: 0 ' && ok "Certificado verificado" || mal "No verifica (64 = falta la IP en el SAN; 19/20/21 = CA equivocada)"
$C -s https://$IP_SERVIDOR/health; E1=$?; echo "  exit con CA=$E1"
$CURL -s https://$IP_SERVIDOR/health >/dev/null; E2=$?; echo "exit sin CA=$E2"
[ $E1 -eq 0 ] && ok "Con CA conecta" || mal "Con CA falla (exit $E1)"
[ $E2 -eq 60 ] && ok "Sin CA se rechaza" || mal "Sin CA no dio 60 (exit $E2)"

# ================= PRUEBA 3 =================
echo; echo "=== Prueba 3: la cookie de sesion solo viaja por HTTPS ==="
$C -s -o /dev/null -w "  registro: HTTP %{http_code} (201 nuevo, 409 ya existe)\n" -X POST https://$IP_SERVIDOR/api/registro -H 'Content-Type: application/json' -d '{"nombre":"Ana","email":"ana@prueba.co","contrasena":"clave-de-ana-123"}'
L=$($C -si -X POST https://$IP_SERVIDOR/api/auth/login -H 'Content-Type: application/json' -d '{"email":"ana@prueba.co","password":"clave-de-ana-123"}' | grep -iE '^HTTP|set-cookie' | tr -d '\r' | sed -E 's/(session=)[^;]+/\1<recortada>/'); echo "$L"
echo "$L" | grep -q ' 200' && ok "Login 200" || mal "Login no dio 200 (si está vacío: curl no conectó, mira la prueba 2)"
echo "$L" | grep -qi 'set-cookie.*Secure' && ok "Cookie con Secure" || mal "Cookie sin Secure"
echo "$L" | grep -qi 'set-cookie.*HttpOnly' && ok "Cookie con HttpOnly" || mal "Cookie sin HttpOnly"

# ================= PRUEBA 4 =================
echo; echo "=== Prueba 4: la captura del trafico en el 443 no muestra la contrasena ==="
CAP=s1cap$(date +%H%M%S)                          # nombre del contenedor temporal de captura
kubectl -n polebet debug "$GW" --image=nicolaka/netshoot --profile=netadmin --container=$CAP -- timeout 40 tcpdump -l -i any -A -s 0 'tcp dst port 443' >/dev/null
for i in $(seq 1 60); do                          # espera hasta 2 min a que la captura esté corriendo
  [ -n "$(kubectl -n polebet get pod $GW -o jsonpath="{.status.ephemeralContainerStatuses[?(@.name==\"$CAP\")].state.running}")" ] && break; sleep 2
done
sleep 3
CODIGO=$($C -s -o /dev/null -w '%{http_code}' -X POST https://$IP_SERVIDOR/api/auth/login -H 'Content-Type: application/json' -d '{"email":"ana@prueba.co","password":"clave-de-ana-123"}'); echo "  login durante la captura: HTTP $CODIGO"
for i in $(seq 1 30); do                          # espera a que termine la captura
  [ -n "$(kubectl -n polebet get pod $GW -o jsonpath="{.status.ephemeralContainerStatuses[?(@.name==\"$CAP\")].state.terminated}")" ] && break; sleep 2
done
SALIDA=$(kubectl -n polebet logs $GW -c $CAP 2>/dev/null | grep -a -E 'password| IP ')
echo "$SALIDA" | head -8 | cut -c1-150
PAQ=$(echo "$SALIDA" | grep -ac ' IP '); PASS=$(echo "$SALIDA" | grep -ac 'password')
echo "  paquetes vistos: $PAQ | lineas con 'password': $PASS"
if [ "$CODIGO" != "200" ] || [ "$PAQ" -eq 0 ]; then mal "Prueba no válida: el login no dio 200 o la captura no vio paquetes"
elif [ "$PASS" -eq 0 ]; then ok "Se ven los paquetes del login pero no la contraseña"
else mal "Aparece 'password' en la captura"; fi

# ================= PRUEBA 5 =================
echo; echo "=== Prueba 5: la llave de la CA no esta en el cluster ==="
kubectl -n polebet exec deploy/gateway -- ls /etc/nginx/certs
kubectl -n polebet get secrets -o go-template='{{range .items}}{{.metadata.name}}:{{range $k, $v := .data}} {{$k}}{{end}}{{"\n"}}{{end}}'
kubectl -n polebet exec deploy/gateway -- ls /etc/nginx/certs | grep -q ca.key && mal "ca.key está en el Gateway" || ok "ca.key no está en el Gateway"
kubectl -n polebet get secrets -o go-template='{{range .items}}{{range $k, $v := .data}}{{$k}}{{"\n"}}{{end}}{{end}}' | grep -q '^ca.key$' && mal "ca.key está en un Secret" || ok "ca.key no está en ningún Secret"

echo; echo "=== Fin S1 DESPUES ${PC:-PC1} | $(date '+%F %T') | fallas: $FALLAS ==="
