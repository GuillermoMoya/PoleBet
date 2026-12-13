# Seguridad S1: Secure Channel en Kubernetes (T4-13.1)

**Dueño:** Juan Diego
**Patrón del P3:** Secure Channel
**Táctica (Bass, §11.2):** *Encrypt data* (resistir)
**Rama:** `p4/seguridad-s1-v2`

En el P4 todo pasa a k3s, y el escenario 1 del P3 se tiene que seguir cumpliendo.
El tramo cliente → Gateway viaja cifrado con TLS, `http://` redirige a `https://`,
la cookie de sesión lleva `Secure`, y nadie que capture el tráfico lee la contraseña.

**El "antes" no se repite.** Es el del P3, congelado en el tag `p3-final`: sección 4.1,
"Escenario 1 — Secure Channel", de `p3_2e.pdf` (la contraseña en claro en la captura del
puerto 80 y la cookie sin `Secure`). Aquí va solo el "después" en Kubernetes: cada
comando, lo que se espera ver y el espacio para la captura de cada punto de control
(PC1, PC2, PC3).

## Qué cambia respecto al P3

| En Compose (P3) | En Kubernetes (P4) |
|---|---|
| Se entra por `https://localhost` | Se entra por `https://<IP_SERVIDOR>`. El Service `gateway` es `LoadBalancer` en 80 y 443, y el ServiceLB de k3s lo publica en el nodo servidor ([`k8s/README.md`](../../../../k8s/README.md), sección 3) |
| SAN del certificado: `localhost`, `gateway`, `127.0.0.1` | Además `gateway.polebet.svc.cluster.local` y las IPv4 de `CERT_IPS` (PR #62). Sin la IP del servidor en el SAN, `curl --cacert` falla |
| Certificado y llave montados desde `services/gateway/certs/` | Van en el Secret `gateway-tls`, que crea `scripts/k8s-secretos.sh` (T4-03), montado en la misma ruta con modo `0400`: `/etc/nginx/certs/polebet.crt` y `polebet.key` ([`k8s/apps/gateway/deployment.yaml`](../../../../k8s/apps/gateway/deployment.yaml)) |
| La captura se hacía con `docker run --net container:arqui_gateway` | Se hace con un contenedor efímero en el pod del Gateway (`kubectl debug`), que comparte la red del pod |
| `nginx.conf` sin cambios de TLS | Tampoco cambia: el server del 80 sigue con `return 301 https://$host$request_uri` y el del 443 con `listen 443 ssl`. En Kubernetes solo cambian el `resolver` y los nombres de los servicios (M1 y M2 del roadmap, T4-04g) |
| Usuarios con `SESSION_COOKIE_SECURE: "true"` en el compose | Igual, en el `env:` de [`k8s/apps/usuarios/deployment.yaml`](../../../../k8s/apps/usuarios/deployment.yaml) |

**Qué protege el S1 en el cluster y qué no.** El S1 cubre el tramo que sale del cluster,
cliente → Gateway, que es el mismo del P3:

- **Entrada por la LAN.** Sin TLS, cualquiera en la misma red leería el tráfico. Es el caso del P3.
- **Entrada por Tailscale.** WireGuard ya cifra el tramo entre las dos máquinas. TLS
  agrega dos cosas: el cliente verifica que habla con el Gateway (la CA del proyecto), y el
  cifrado llega hasta Nginx, no solo hasta donde termina el túnel.

Detrás del Gateway, las peticiones siguen en HTTP plano dentro del cluster, como en el P3
dentro de la red de Docker:

- Gateway → Usuarios (el login): los dos pods están fijados al nodo servidor, así que ese
  tráfico no sale de la máquina. Si el D1 llega a replicar Usuarios, sus réplicas en otros
  nodos quedan en el caso siguiente.
- Hacia pods de otro nodo: la red de pods viaja por `tailscale0` (`--flannel-iface tailscale0`
  en [`k8s/cluster/instalar-nodo.sh`](../../../../k8s/cluster/instalar-nodo.sh)), así que
  WireGuard lo cifra entre máquinas.
- El mTLS de Linkerd (D2) no cubre los saltos que salen del Gateway, porque el Gateway queda
  sin sidecar.

## Antes de empezar

Todo se corre en Git Bash (Windows) o bash (Linux), desde la raíz del repo, con `kubectl`
apuntando al cluster. En Windows, antes de nada: `export MSYS_NO_PATHCONV=1`, como en el P3.

### Variables

```bash
IP_SERVIDOR=$(kubectl -n polebet get svc gateway -o jsonpath='{.status.loadBalancer.ingress[0].ip}'); echo "$IP_SERVIDOR"
CA=services/gateway/certs/ca.crt
CURL=curl                               # Linux. En Windows (Git Bash), esta otra en su lugar:
# CURL=/c/Windows/System32/curl.exe
C="$CURL --ssl-no-revoke --cacert $CA"
GW=$(kubectl -n polebet get pod -l app=gateway -o jsonpath='{.items[0].metadata.name}'); echo "$GW"
```

- **`IP_SERVIDOR`** es la IP que el ServiceLB publica para el Gateway. Como el servidor se
  instala con `--node-external-ip <IP Tailscale>`, debe salir la IP de Tailscale del servidor
  (`100.x.x.x`). Si sale vacía o distinta, se usa la que da `tailscale ip -4` en el servidor.
- **Entrada por la LAN.** Si también se va a entrar por la IP de la LAN del servidor, se
  repiten las pruebas con esa IP, y tiene que estar también en el SAN (paso siguiente).
- **En Windows se usa el curl de Windows, no el de Git Bash.** Los dos usan Schannel, pero
  el que trae Git Bash (8.6.0) no reconoce IPs en el SAN: con `https://<IP>` falla con
  `exit 60` aunque la IP esté en el certificado. El de `C:\Windows\System32` (8.22.0 en
  Windows 11) sí las reconoce. Se comprobó con un servidor TLS local y un certificado de
  `generar-certs.sh` con `CERT_IPS`. Va con la ruta completa porque en Git Bash `curl.exe`
  encuentra primero el de Git Bash. Con `localhost` (el caso del P3) los dos funcionan.
- **`--ssl-no-revoke`** lo necesita el curl de Windows, que no puede consultar la revocación
  de una CA local. En Linux no estorba.
- **Nunca se usa `-k`:** el certificado se verifica con `--cacert`.

### El certificado tiene que tener la IP del servidor en el SAN

Se genera en la máquina que tiene la CA y antes de crear los Secrets (T4-03):

```bash
CERT_IPS="<IP Tailscale del servidor> <IP LAN del servidor>" scripts/generar-certs.sh --forzar
```

`--forzar` crea una CA nueva. Después hay que:

1. Volver a crear el Secret del Gateway con `scripts/k8s-secretos.sh`.
2. Reiniciar el Gateway con `kubectl -n polebet rollout restart deploy/gateway`. Nginx no vuelve
   a leer el certificado por su cuenta cuando cambia el Secret.
3. Repartir el `ca.crt` nuevo a quien use la CLI o corra estas pruebas.

Si ya hay certificados y se pasa `CERT_IPS` sin `--forzar`, el script no los toca y muestra
el comando para regenerarlos.

---

## Pruebas

### 1. El certificado lleva la IP del servidor y es el que sirve el Gateway

```bash
openssl x509 -in services/gateway/certs/polebet.crt -noout -ext subjectAltName
openssl x509 -in services/gateway/certs/polebet.crt -noout -fingerprint -sha256
openssl s_client -connect $IP_SERVIDOR:443 </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256 2>/dev/null
```

Lo esperado:

```
X509v3 Subject Alternative Name:
    DNS:localhost, DNS:gateway, DNS:gateway.polebet.svc.cluster.local, IP Address:127.0.0.1, IP Address:<IP_SERVIDOR>
sha256 Fingerprint=AB:CD:...
sha256 Fingerprint=AB:CD:...        <- la misma huella
```

Las dos huellas iguales prueban que el Gateway sirve el certificado recién generado.
Si son distintas, el Secret o el pod son de antes: se repiten los pasos 1 y 2 de
"Antes de empezar".

| PC | Captura |
|---|---|
| PC1 | `img/pc1-01-certificado.png` |
| PC3 | `img/pc3-01-certificado.png` |

### 2. HTTP redirige a HTTPS y el canal es TLS 1.3 verificado

```bash
$CURL -sI http://$IP_SERVIDOR/login | grep -iE '^HTTP|^location'
openssl s_client -connect $IP_SERVIDOR:443 -CAfile $CA -verify_ip $IP_SERVIDOR </dev/null 2>/dev/null | grep -E 'Cipher is|Verify return' | head -2
$C -s https://$IP_SERVIDOR/health; echo "  exit con CA=$?"
$CURL -s https://$IP_SERVIDOR/health; echo "exit sin CA=$?"
```

Lo esperado:

```
HTTP/1.1 301 Moved Permanently
Location: https://<IP_SERVIDOR>/login
New, TLSv1.3, Cipher is TLS_AES_256_GCM_SHA384
Verify return code: 0 (ok)
{"estado":"ok","servicio":"gateway"}  exit con CA=0
exit sin CA=60
```

- **`-verify_ip`** hace que `openssl` compruebe además que la IP esté en el SAN. Si no está,
  sale `Verify return code: 64 (IP address mismatch)`.
- **El cifrado** puede variar según el `openssl` del cliente; lo que importa es `TLSv1.3` y
  `Verify return code: 0 (ok)`. En el P3 salió `TLS_AES_256_GCM_SHA384`.
- **`exit sin CA=60`:** sin la CA, curl no confía en el Gateway, que es lo correcto.
- **Si el curl con CA da `exit=60`,** el certificado no tiene esa IP en el SAN, o en
  Windows se está usando el curl de Git Bash (ver "Variables").

| PC | Captura |
|---|---|
| PC1 | `img/pc1-02-redireccion-tls.png` |
| PC2 (load-balancer) | `img/pc2a-02-redireccion-tls.png` |
| PC2 (service-mesh) | `img/pc2b-02-redireccion-tls.png` |
| PC3 | `img/pc3-02-redireccion-tls.png` |

### 3. La cookie de sesión solo viaja por HTTPS

Con una jugadora de prueba (el registro da `409` si ya existe, y no importa):

```bash
$C -s -X POST https://$IP_SERVIDOR/api/registro -H 'Content-Type: application/json' -d '{"nombre":"Ana","email":"ana@prueba.co","contrasena":"clave-de-ana-123"}'; echo
$C -si -X POST https://$IP_SERVIDOR/api/auth/login -H 'Content-Type: application/json' -d '{"email":"ana@prueba.co","password":"clave-de-ana-123"}' | grep -iE '^HTTP|set-cookie'
```

Lo esperado:

```
HTTP/1.1 200 OK
set-cookie: session=eyJhbGciOi...; HttpOnly; Max-Age=7200; Path=/; SameSite=lax; Secure
```

`Secure` hace que el navegador nunca mande la cookie por `http://`. En la captura se
recorta el valor de la cookie.

| PC | Captura |
|---|---|
| PC1 | `img/pc1-03-cookie-secure.png` |
| PC2 (load-balancer) | `img/pc2a-03-cookie-secure.png` |
| PC2 (service-mesh) | `img/pc2b-03-cookie-secure.png` |
| PC3 | `img/pc3-03-cookie-secure.png` |

### 4. La captura del tráfico en el 443 no muestra la contraseña

Es la misma prueba del P3. Una terminal escucha lo que recibe el Gateway en el 443 y otra
inicia sesión. Se necesitan **dos terminales**, con las variables de "Antes de empezar" en
las dos.

```bash
# terminal 1: escucha 90 s en la red del pod del Gateway (contenedor efímero)
kubectl -n polebet debug -i "$GW" --image=nicolaka/netshoot --profile=netadmin -- timeout 90 tcpdump -l -i any -A -s 0 'tcp dst port 443' | grep -a --line-buffered -E 'password| IP '
```

```bash
# terminal 2: login por HTTPS, mientras la terminal 1 escucha
$C -s -w '\n%{http_code}\n' -X POST https://$IP_SERVIDOR/api/auth/login -H 'Content-Type: application/json' -d '{"email":"ana@prueba.co","password":"clave-de-ana-123"}'
```

Lo esperado:

```
terminal 1:  12:00:01.123456 eth0  In  IP <origen>.51514 > 10.42.0.x.443: Flags [S], ...
             12:00:01.234567 eth0  In  IP <origen>.51514 > 10.42.0.x.443: Flags [P.], ...
             ...                    (ninguna línea con "password")
terminal 2:  {"id":"...","nombre":"Ana","email":"ana@prueba.co","rol":"player"}
             200
```

Las líneas con ` IP ` son el control de la prueba: demuestran que la captura sí ve los
paquetes del login. Si la terminal 1 no imprime nada, la captura no estaba viendo tráfico
y la prueba no vale. Que entre todas esas líneas no aparezca `password` es el resultado:
el cuerpo del login viaja cifrado.

Notas sobre `kubectl debug`:

- **Por qué un contenedor efímero.** Es el equivalente en Kubernetes del
  `--net container:arqui_gateway` del P3: comparte la red del pod, así que ve lo mismo que
  recibe Nginx.
- **`--profile=netadmin`** le da a ese contenedor `NET_ADMIN` y `NET_RAW`, que `tcpdump`
  necesita. El contenedor del Gateway no se toca.
- **`timeout 90`** corta la captura sola, porque el contenedor efímero sigue corriendo si
  solo se cierra `kubectl`.
- **Rastro que deja.** Los contenedores efímeros no se pueden quitar: quedan listados en el
  pod (`kubectl describe pod`) hasta que el pod se recrea, por ejemplo con el siguiente
  `rollout restart`. No cambian nada del Gateway.
- **IP de origen.** Para el S1 da igual cuál salga. Conviene anotarla para el S5: si es
  la del cliente, el Gateway ve la IP real; si es una `10.42.x.x`, el ServiceLB la está
  reemplazando (su script hace `MASQUERADE`), y eso se le avisa a Michael. En el cluster
  de prueba salió la IP real al entrar por la IP del servidor, y la del pod `svclb` al
  entrar por la de un agente.

**Alternativa sin contenedor efímero**, en el nodo servidor (pide `sudo` en esa máquina):

```bash
sudo timeout 90 tcpdump -l -i any -A -s 0 'tcp dst port 443' | grep -a --line-buffered -E 'password| IP '
```

| PC | Captura |
|---|---|
| PC1 | `img/pc1-04-captura-443.png` |
| PC3 | `img/pc3-04-captura-443.png` |

### 5. La llave de la CA no está en el cluster

El Gateway solo necesita su certificado y su llave. `ca.key` firma certificados, así que
se queda en la máquina que corrió `generar-certs.sh`.

```bash
kubectl -n polebet exec deploy/gateway -- ls /etc/nginx/certs
kubectl -n polebet get secrets -o go-template='{{range .items}}{{.metadata.name}}:{{range $k, $v := .data}} {{$k}}{{end}}{{"\n"}}{{end}}'
```

Lo esperado:

```
polebet.crt
polebet.key

gateway-tls: polebet.crt polebet.key
<otros secrets>: ...                  (en ninguno aparece ca.key)
```

El `go-template` imprime solo el nombre de cada Secret y sus claves, nunca los valores, así
que la salida se puede capturar sin exponer nada.

| PC | Captura |
|---|---|
| PC1 | `img/pc1-05-sin-llave-ca.png` |
| PC3 | `img/pc3-05-sin-llave-ca.png` |

### 6. Después del merge de la malla (PC2 de `p4/service-mesh` y PC3)

Según el D2, el Gateway queda **sin** sidecar de Linkerd: es el borde y termina el TLS del
cliente. Se comprueba que siga así después del merge de la malla.

```bash
kubectl -n polebet get pod -l app=gateway -o custom-columns='POD:.metadata.name,CONTENEDORES:.spec.containers[*].name'
```

Lo esperado:

```
POD               CONTENEDORES
gateway-xxxxx     gateway
```

Después se repiten las pruebas 2, 3 y 4, que tienen que salir iguales.

| PC | Captura |
|---|---|
| PC2 (service-mesh) | `img/pc2b-06-gateway-sin-sidecar.png` |
| PC3 | `img/pc3-06-gateway-sin-sidecar.png` |

---

## Configuración que se revisa en el PC1

Los manifiestos del Gateway (`k8s/apps/gateway/`, #67) y `scripts/k8s-secretos.sh` (#70) ya
están en `main`. En el PC1 se confirma que el cluster quedó como dicen:

| Qué | Comando | Lo esperado |
|---|---|---|
| Service `gateway` | `kubectl -n polebet get svc gateway -o yaml` | `type: LoadBalancer`, `externalTrafficPolicy: Local`, puertos 80 y 443, sin 8080 |
| Montaje del certificado | `kubectl -n polebet exec deploy/gateway -- ls /etc/nginx/certs` | `polebet.crt` y `polebet.key` |
| Nginx sigue terminando TLS | `kubectl -n polebet exec deploy/gateway -- nginx -T 2>/dev/null \| grep -nE 'listen\|ssl_certificate'` | `listen 80`, `listen 443 ssl`, `listen 8080` y las dos líneas `ssl_certificate` con las rutas de `/etc/nginx/certs/` |
| Cookie `Secure` | `kubectl -n polebet get deploy usuarios -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="SESSION_COOKIE_SECURE")].value}'` | `true` |

## Prueba en el cluster de prueba (10 de diciembre)

**No es un punto de control.** Se corrió en un k3d de 3 nodos (un servidor y dos agentes, en
contenedores de Docker, sin Tailscale) con `main` y los Secrets del #70, entrando por
`https://localhost`. Salió:

- Solo `polebet.crt` y `polebet.key` montados en el Gateway, y ningún Secret con `ca.key`.
- TLS 1.3 con la CA verificada, y `http://` redirige con `301`.
- La cookie de sesión sale con `Secure`.

Sirve para saber que los comandos funcionan; la evidencia del documento sale del PC3 en el
cluster del equipo.

## Cuándo se corre

| Punto de control | Cuándo | Pruebas |
|---|---|---|
| PC1 | En cuanto el cluster del equipo esté arriba. La tanda 1 ya está en `main` | 1 a 5 y la tabla de configuración |
| PC2 (load-balancer) | El D1 ya entró (#72), así que el cluster se levanta con él: esta corrida sale junto con el PC1 | 2 y 3 |
| PC2 (service-mesh) | Después del merge de `p4/service-mesh` | 2, 3 y 6 |
| PC3 | Con todo mergeado. Es la evidencia que va al documento | 1 a 6 |

## Qué cambia en las vistas

- **Vista de componentes y conectores:** sin cambios. El conector Web front-end → API
  Gateway sigue siendo HTTPS, y el Gateway sigue siendo el único punto que termina TLS.
- **Vista de despliegue:** el Gateway corre en el nodo servidor, publicado en 80 y 443
  por el ServiceLB de k3s. El certificado y la llave llegan como Secret montado en
  `/etc/nginx/certs/`. La CA (`ca.key`) queda fuera del cluster.
