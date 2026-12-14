#!/usr/bin/env bash
# S1 Secure Channel - DESPUES - pruebas 1 a 5 en el cluster

# ================= VARIABLES =================
export KUBECONFIG=~/.kube/polebet.yaml           # kubeconfig del cluster (control plane de Tomás)
REPO=~/polebets                                  # raíz del repo en Kali
IP_SERVIDOR=100.77.200.64                        # IP Tailscale de Tomás
CA=$REPO/services/gateway/certs/ca.crt           # CA local del equipo
CURL=curl
C="$CURL --ssl-no-revoke --cacert $CA"           # curl que verifica con nuestra CA
NS=polebet                                       # namespace de PoleBet
cd $REPO || exit 1

echo "=== S1 Secure Channel | DESPUES | ${PC:-PC1} | $(date '+%F %T') ==="
GW=$(kubectl -n $NS get pod -l app=gateway -o jsonpath='{.items[0].metadata.name}'); echo "GW=$GW"
[ -z "$GW" ] && { echo "kubectl no conecta: revisa $KUBECONFIG"; exit 1; }

# ================= PRUEBA 1 =================
echo; echo "=== Prueba 1: el certificado lleva la IP del servidor y es el que sirve el Gateway ==="
kubectl -n $NS get secret gateway-tls -o jsonpath='{.data.polebet\.crt}' | base64 -d > /tmp/polebet.crt
openssl x509 -in /tmp/polebet.crt -noout -ext subjectAltName
openssl x509 -in /tmp/polebet.crt -noout -fingerprint -sha256
openssl s_client -connect $IP_SERVIDOR:443 </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256

# ================= PRUEBA 2 =================
echo; echo "=== Prueba 2: HTTP redirige a HTTPS y el canal es TLS 1.3 verificado ==="
$CURL -sI http://$IP_SERVIDOR/login | grep -iE '^HTTP|^location'
openssl s_client -connect $IP_SERVIDOR:443 -CAfile $CA -verify_ip $IP_SERVIDOR </dev/null 2>/dev/null | grep -E 'Cipher is|Verify return' | head -2
$C -s https://$IP_SERVIDOR/health; echo "  exit con CA=$?"
$CURL -s https://$IP_SERVIDOR/health; echo "exit sin CA=$?"

# ================= PRUEBA 3 =================
echo; echo "=== Prueba 3: la cookie de sesion solo viaja por HTTPS ==="
$C -s -X POST https://$IP_SERVIDOR/api/registro -H 'Content-Type: application/json' -d '{"nombre":"Ana","email":"ana@prueba.co","contrasena":"clave-de-ana-123"}'; echo
$C -si -X POST https://$IP_SERVIDOR/api/auth/login -H 'Content-Type: application/json' -d '{"email":"ana@prueba.co","password":"clave-de-ana-123"}' | grep -iE '^HTTP|set-cookie' | sed -E 's/(session=)[^;]+/\1<recortada>/'

# ================= PRUEBA 4 =================
echo; echo "=== Prueba 4: la captura del trafico en el 443 no muestra la contrasena ==="
CAP=s1cap$(date +%H%M%S)                         # nombre del contenedor temporal de captura
kubectl -n $NS debug "$GW" --image=nicolaka/netshoot --profile=netadmin --container=$CAP -- timeout 40 tcpdump -l -i any -A -s 0 'tcp dst port 443' >/dev/null
for i in $(seq 1 60); do [ -n "$(kubectl -n $NS get pod $GW -o jsonpath="{.status.ephemeralContainerStatuses[?(@.name==\"$CAP\")].state.running}")" ] && break; sleep 2; done
sleep 3
$C -s -w '\n%{http_code}\n' -X POST https://$IP_SERVIDOR/api/auth/login -H 'Content-Type: application/json' -d '{"email":"ana@prueba.co","password":"clave-de-ana-123"}'
for i in $(seq 1 30); do [ -n "$(kubectl -n $NS get pod $GW -o jsonpath="{.status.ephemeralContainerStatuses[?(@.name==\"$CAP\")].state.terminated}")" ] && break; sleep 2; done
echo "--- captura (lineas con ' IP ' o 'password'):"
kubectl -n $NS logs $GW -c $CAP | grep -a -E 'password| IP ' | cut -c1-150

# ================= PRUEBA 5 =================
echo; echo "=== Prueba 5: la llave de la CA no esta en el cluster ==="
kubectl -n $NS exec deploy/gateway -- ls /etc/nginx/certs
kubectl -n $NS get secrets -o go-template='{{range .items}}{{.metadata.name}}:{{range $k, $v := .data}} {{$k}}{{end}}{{"\n"}}{{end}}'

echo; echo "=== Fin S1 DESPUES ${PC:-PC1} | $(date '+%F %T') ==="
