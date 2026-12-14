# Seguridad S4 — Autenticación entre servicios en Kubernetes (T4-13.4)

**Dueño:** William
**Patrón del P3:** Autenticación entre servicios: identidad firmada del jugador y un token por cada par de servicios
**Tácticas (Bass, §11.2):** *Authenticate actors* y *Authorize actors* (resistir)

En el P4 todo pasa a k3s, y el escenario 4 del P3 se tiene que seguir cumpliendo. El criterio del roadmap es
"una llamada directa sin token sigue recibiendo 401".

**El "antes" no se repite.** Es el del P3, congelado en el tag `p3-final`:
[`documentation/prototipo3/escenario-4-auth-servicios/`](../../../prototipo3/escenario-4-auth-servicios/README.md).
Aquí van las mismas pruebas del "después" del P3, con los mismos números, contra el cluster, más las que solo
tienen sentido en Kubernetes.

## Qué cambia respecto al P3

| En Compose (P3) | En Kubernetes (P4) |
|---|---|
| Tokens de servicio en el `environment` de cada contenedor, desde el `.env` | Un Secret por servicio (`*-env`), creado con `scripts/k8s-secretos.sh` (T4-03) y montado con `envFrom` solo en ese Deployment |
| Llave privada de identidad como secreto de Compose, solo en Usuarios | Secret `identidad-privada`, montado solo en Usuarios en `/run/secrets/identidad_llave_privada` |
| Llave pública montada en el Orquestador y el Motor | ConfigMap `identidad-publica` en `/etc/polebet/identidad.pub`, solo en esos dos |
| Las redes Docker del S3 decidían quién llegaba a quién | NetworkPolicy con default deny (S3, Tomás). Los enlaces que no están en la vista C&C se rechazan **antes** de llegar a pedir el token |
| La prueba 25: el Orquestador no arranca con dos tokens iguales | Los Secrets traen cada token en pareja (llamador = destino) y distinto de los demás. El script de la T4-03 rechaza tokens repetidos o cortos antes de crear nada |
| — | Con la malla (D2), Linkerd agrega mTLS entre los pods. El token sigue siendo lo que decide en cada servicio |

### Qué prueba cada grupo en el cluster

Como la NetworkPolicy corta los enlaces que no existen en la vista C&C, el S4 se prueba **desde los enlaces que
sí están permitidos**: un Gateway comprometido habla con el Orquestador, el Motor y Usuarios, y el Motor y el
Orquestador hablan con Pagos. Desde ahí, sin el token correcto, la respuesta tiene que ser 401.

| # | Prueba | P3 (Compose) | P4 (k3s) |
|---|---|---|---|
| 01 | `X-User-Id` a mano por el Gateway público | 401 | **401** |
| 02–05 | Gateway → Orquestador sin identidad o con `X-User-Id` a mano | 401 | **401** |
| 06 | Pagos → Orquestador con `X-User-Id` a mano | 401 | **rechazada por la NetworkPolicy** |
| 07, 08 | Gateway → WebSocket del Motor sin identidad o con `X-User-Id` | 401 | **401** |
| 09, 10 | `JWT_SECRET` solo en Usuarios; cookie fabricada con el "secreto" del Motor | 401 | **401** (el Motor no tiene secreto) |
| 11, 11k | Dónde está cada llave y qué Secret monta cada Deployment | — | privada solo en Usuarios; pública en Orquestador y Motor |
| 12–15 | Token alterado, firmado con otra llave, `alg: none`, HS256 | 401 | **401** |
| 16 | Token real reusado a los 61 s | 200 → 401 | **200 → 401** |
| 17 | Token alterado → WebSocket del Motor | 401 | **401** |
| 18, 25 | Qué token tiene cada pod; los tokens en los Secrets | uno por par | **uno por par**, iguales en cada pareja; el consumidor no tiene ninguno |
| 19–22 | Motor → Usuarios, Pagos → Usuarios, Pagos → Motor, Usuarios → Pagos | 401 | **rechazadas por la NetworkPolicy** |
| 23 | Orquestador → Usuarios con el token de otro destino | 401 (con el suyo, 200) | **401** (con el suyo, 200) |
| 24 | Llamadas legítimas | 200 / 404 de negocio | **200** / 401 con el token equivocado / 404 de negocio |
| 26 | Gateway → `/internal/users/…` de Usuarios **sin token** | — | **401** |
| 27 | Gateway → `/internal/posiciones` del Motor **sin token** | — | **401** |
| 28 | Motor → `/internal/wallets/…` de Pagos **sin token** | — | **401** |
| 29 | Orquestador → `/internal/wallets/…` de Pagos **sin token** | — | **401** |
| R1–R8 | Regresión por el Gateway | 200/201/101 | **200/201/101**; la apuesta llega a la regla de negocio (404, no 401) |

26 a 29 son el criterio del roadmap tal cual: una llamada directa a una ruta interna, sin token, desde un pod
que la red sí deja pasar.

**07, 08 y 17 van sin `Origin`.** El Motor revisa el origen antes que la identidad: con un origen que no está
en `ALLOWED_ORIGINS` respondería 403 sin mirar el token, y la prueba no diría nada del S4. Sin `Origin`, lo único
que decide es la autenticación.

**Rechazada por la NetworkPolicy.** En el k3s de prueba se ve como `Connection refused`; según el nodo también
puede verse como timeout (así lo documenta el S3). En los dos casos la llamada no llega al servicio.

## Cómo se corre

Desde la raíz del repo, con `kubectl` apuntando al cluster. Necesita `curl`, `python3` y `openssl` 3.x, y que
el certificado tenga la IP del servidor (T4-13.1):

```bash
BASE_URL=https://<IP_SERVIDOR> \
  bash documentation/prototipo4/seguridad/s4-auth-servicios/capturar.sh \
  documentation/prototipo4/seguridad/s4-auth-servicios/salidas/pc3
```

- En el servidor de k3s: `KUBECTL="sudo kubectl"`. Sin `kubectl` instalado, desde Docker:
  `KUBECTL="docker run --rm -i --network host -v $HOME/.kube:/root/.kube:ro alpine/k8s:1.31.4 kubectl"`.
- `CA` es el `ca.crt` de quien generó los certificados que tiene el cluster. El Secret `gateway-tls` no lo
  trae, así que hay que pedirlo. Es público: se comparte el `ca.crt`, nunca el `ca.key`.
- Si el certificado del Gateway no trae la IP del servidor, sino solo `localhost` y `gateway` (lo que deja
  `scripts/generar-certs.sh` sin `CERT_IPS`), se entra por el nombre y `curl` lo resuelve a la IP. El
  certificado se sigue verificando y no hace falta `-k`:
  `BASE_URL=https://gateway GATEWAY_IP=<IP_SERVIDOR> CA=<ca.crt del cluster> bash …/capturar.sh …`.
- Cada prueba deja `NN-nombre.txt` con el comando exacto y lo que respondió, y `resumen.txt` lista el código de
  cada una. En los comandos, `kx <servicio> …` es `kubectl -n polebet exec deploy/<servicio> -c <servicio> -- …`
  (con `-c`, no se entra al sidecar de Linkerd).
- Registra a `e4.victima@polebet.co` y `e4.atacante@polebet.co` si no existen, y saca el id de la víctima de su
  propia identidad firmada.
- R3 hace una compra real a nombre de la víctima, y la prueba 16 espera 61 s. Con un filtro se repiten solo
  algunas: `… capturar.sh <salidas> '^2[6-9]-'`.

## Puntos de control

Como en S2 y S3:

- **PC1:** sistema completo en Kubernetes. Tomado en el cluster del equipo (ver abajo).
- **PC3:** al final, tras `p4/service-mesh`. Es la que va al documento: confirma que con Linkerd las llamadas
  sin token siguen recibiendo 401 y que la regresión sigue en verde. Va en `salidas/pc3/`.

## PC1 en el cluster del equipo

Tomado el 2026-12-14 entre las 02:35 y las 02:37 UTC, en el cluster k3s v1.37.3 de 4 nodos unidos por Tailscale
(`jarvis` como servidor; `fedora`, `kali` y `cosqmint-desktop` como agentes), sin Linkerd todavía. El script
corrió desde uno de los agentes:

```bash
BASE_URL=https://gateway GATEWAY_IP=100.77.200.64 CA=<ca.crt del cluster> \
  bash documentation/prototipo4/seguridad/s4-auth-servicios/capturar.sh \
  documentation/prototipo4/seguridad/s4-auth-servicios/salidas/pc1
```

El certificado del Gateway del cluster solo trae `localhost`, `gateway` y `127.0.0.1`, por eso se entró por el
nombre con `GATEWAY_IP`. Salidas: [`salidas/pc1/`](salidas/pc1/) y el [resumen](salidas/pc1/resumen.txt). Dónde
corría cada pod e imagen: `estado-inicial.txt` del C4
([`../../c4-circuit-breaker/k8s/despues/salidas/`](../../c4-circuit-breaker/k8s/despues/salidas/estado-inicial.txt)),
tomado un minuto después, a las 02:38:38 UTC.

**Resultado: 38 de 38, igual línea por línea que la prueba local.** Las llamadas directas sin token a rutas
internas (26 a 29) recibieron 401, que es el criterio del roadmap. Las suplantaciones y los tokens falsos,
vencidos o alterados también recibieron 401. Los enlaces que no existen en la vista C&C (06 y 19 a 22) los
rechazó la NetworkPolicy, ahora con los pods en nodos distintos. La regresión pasó completa.

Antes de guardar las salidas se buscaron en ellas los 13 valores de secretos que tienen los contenedores del
cluster (`JWT_SECRET`, tokens de servicio y contraseñas): ninguno aparece. La prueba 09 guarda solo el hash del
secreto, y la 25 solo hashes cortos de los tokens.

## Prueba local (k3s de un nodo)

Tomada el 2026-12-13 en un k3s v1.31.4 de un nodo en Docker, con los manifiestos de `main` (`e0c6c45`),
las NetworkPolicy de `k8s/red/`, los Secrets de `scripts/k8s-secretos.sh` y las imágenes `polebet2e/*:p4`.
Estado del cluster: [`prueba-local/estado-del-cluster.txt`](prueba-local/estado-del-cluster.txt). Salidas:
[`prueba-local/salidas/`](prueba-local/salidas/) y el [resumen](prueba-local/salidas/resumen.txt).

**Resultado: 38 de 38 pruebas como se esperaba.** Todas las suplantaciones y llamadas sin token por los enlaces
permitidos recibieron 401, las que van por enlaces que no existen las cortó la NetworkPolicy, y la regresión
pasó completa.

Fragmentos:

```
$ kx motor sh -c "wget -T 5 -qO- http://pagos:8000/internal/wallets/$VICTIMA 2>&1"
wget: server returned error: HTTP/1.1 401 Unauthorized
command terminated with exit code 1

$ kx gateway curl -s -w '\nHTTP %{http_code}\n' http://usuarios:8001/internal/users/$VICTIMA
{"detail":"Token de servicio inválido"}
HTTP 401
```

```
  orquestador-env/TOKEN_HACIA_PAGOS        sha256=4fd24199462b
  pagos-env/TOKEN_DESDE_ORQUESTADOR        sha256=4fd24199462b

  motor-env/TOKEN_HACIA_PAGOS              sha256=3c0cd689d528
  pagos-env/TOKEN_DESDE_MOTOR              sha256=3c0cd689d528
```
