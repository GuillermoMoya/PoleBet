#!/usr/bin/env bash
# P4 (T4-03): crea en Kubernetes los Secrets y ConfigMaps que en Compose salen
# del .env, de los certificados del Gateway y de las llaves de identidad.
# Ningún YAML del repo ni ninguna imagen lleva secretos: este script los toma
# de los archivos locales (todos en .gitignore) y los carga en el cluster.
#
# Cada Secret va solo al pod que lo usa (escenario 4 del P3), con las mismas
# variables que le pasa el compose. Los Deployments los leen con envFrom, así
# que las llaves de cada Secret son los nombres de las variables de entorno.
# La tabla completa está en k8s/apps/README.md.
#
#   apps     usuarios-env, orquestador-env, admin-env, motor-env, ingestor-env,
#            identidad-privada (Secret) e identidad-publica (ConfigMap)
#   datos    postgres-usuarios, mongo, rabbitmq
#   pagos    pagos-env, pagos-consumer-env, postgres-pagos
#   gateway  gateway-tls (polebet.crt y polebet.key; nunca la CA)
#
# Uso, desde la raíz del repo (en Windows, con Git Bash):
#   kubectl apply -f k8s/namespace.yaml          # una vez
#   scripts/k8s-secretos.sh                      # todos los grupos
#   scripts/k8s-secretos.sh datos apps           # solo los grupos nombrados
#
# Antes, como en Compose: cp .env.example .env, scripts/generar-tokens-servicio.sh,
# scripts/generar-llaves-identidad.sh y CERT_IPS="<IP del servidor>"
# scripts/generar-certs.sh.
#
# Se puede correr las veces que haga falta: crea lo que falta y actualiza lo
# que cambió. Un pod lee sus variables solo al arrancar; si ya estaba corriendo:
#   kubectl rollout restart deploy -n polebet
#
# Variables opcionales:
#   KUBECTL     comando de kubectl (por defecto kubectl; en el servidor de k3s,
#               KUBECTL="sudo kubectl")
#   NAMESPACE   namespace (por defecto polebet)
#   ENV_FILE    archivo de variables (por defecto .env)
set -euo pipefail

export MSYS_NO_PATHCONV=1 # Git Bash no debe convertir las rutas

cd "$(dirname "$0")/.."

read -ra KC <<<"${KUBECTL:-kubectl}"
NS="${NAMESPACE:-polebet}"
ENV="${ENV_FILE:-.env}"
GRUPOS_VALIDOS=(apps datos pagos gateway)

LLAVE_PRIVADA=services/usuarios/llaves/identidad.key
LLAVE_PUBLICA=services/usuarios/llaves/identidad.pub
CERT=services/gateway/certs/polebet.crt
CERT_LLAVE=services/gateway/certs/polebet.key

# Muestra la ayuda (las líneas de comentario del encabezado).
ayuda() {
    sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
}

# Termina con un mensaje de error.
falla() {
    echo "Error: $*" >&2
    exit 1
}

# Lee los argumentos: grupos a crear, o -h.
GRUPOS=()
for arg in "$@"; do
    case "$arg" in
        -h | --help)
            ayuda
            exit 0
            ;;
        apps | datos | pagos | gateway) GRUPOS+=("$arg") ;;
        *) falla "grupo desconocido: $arg (usa ${GRUPOS_VALIDOS[*]} o -h)" ;;
    esac
done
if [[ ${#GRUPOS[@]} -eq 0 ]]; then GRUPOS=("${GRUPOS_VALIDOS[@]}"); fi

# quiere GRUPO: 0 si hay que crear ese grupo.
quiere() {
    local g
    for g in "${GRUPOS[@]}"; do [[ $g == "$1" ]] && return 0; done
    return 1
}

# ---- Lectura del .env ------------------------------------------------------

# Lee el .env sin ejecutarlo: solo líneas NOMBRE=valor, sin comentarios, y le
# quita las comillas que envuelvan el valor. Cada una queda en ENV_<NOMBRE>
# (sin arreglos asociativos, para que corra también con el bash 3.2 de macOS).
[[ -f $ENV ]] || falla "no hay $ENV en la raíz. Créalo primero: cp .env.example .env"
while IFS= read -r linea || [[ -n $linea ]]; do
    linea=${linea%$'\r'} # .env guardado en Windows
    [[ $linea =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || continue
    nombre=${BASH_REMATCH[1]}
    valor=${BASH_REMATCH[2]}
    if [[ $valor =~ ^\"(.*)\"$ || $valor =~ ^\'(.*)\'$ ]]; then
        valor=${BASH_REMATCH[1]}
    fi
    printf -v "ENV_$nombre" '%s' "$valor"
done <"$ENV"

# v NOMBRE: imprime el valor de la variable (vacío si no está).
v() {
    local ref="ENV_$1"
    printf '%s' "${!ref:-}"
}

# requeridas NOMBRE...: falla si alguna falta o está vacía. Se revisa todo
# antes de tocar el cluster: dentro de $(...) un error no detendría el script
# y quedaría un Secret con un valor vacío.
requeridas() {
    local n
    for n in "$@"; do
        [[ -n $(v "$n") ]] || falla "falta $n en $ENV (míralo en .env.example)"
    done
}

TOKENS=(TOKEN_ORQUESTADOR_USUARIOS TOKEN_ORQUESTADOR_PAGOS TOKEN_ORQUESTADOR_MOTOR TOKEN_MOTOR_PAGOS)
USUARIOS_DB=(USUARIOS_DB_USER USUARIOS_DB_PASSWORD USUARIOS_DB_NAME)
PAGOS_DB=(PAGOS_DB_USER PAGOS_DB_PASSWORD PAGOS_DB_NAME)
MONGO=(MONGO_USER MONGO_PASSWORD MONGO_DB)
RABBIT=(RABBITMQ_USER RABBITMQ_PASSWORD)
if quiere apps; then
    requeridas "${USUARIOS_DB[@]}" "${MONGO[@]}" "${RABBIT[@]}" JWT_SECRET ADMIN_EMAIL ADMIN_PASSWORD "${TOKENS[@]}"
fi
if quiere datos; then requeridas "${USUARIOS_DB[@]}" "${MONGO[@]}" "${RABBIT[@]}"; fi
if quiere pagos; then requeridas "${PAGOS_DB[@]}" "${RABBIT[@]}" "${TOKENS[@]}"; fi

# Los servicios no arrancan con tokens cortos o repetidos: se revisa aquí
# para que el error salga ahora y no como un pod en CrashLoopBackOff.
if quiere apps || quiere pagos; then
    for t in "${TOKENS[@]}"; do
        valor=$(v "$t")
        ((${#valor} >= 32)) || falla "$t tiene menos de 32 caracteres (scripts/generar-tokens-servicio.sh --forzar)"
        for otro in "${TOKENS[@]}"; do
            [[ $otro == "$t" || $(v "$otro") != "$valor" ]] || falla "$t es igual a $otro; cada par necesita el suyo"
        done
    done
fi

# ---- Archivos ----------------------------------------------------------------

if quiere apps; then
    [[ -f $LLAVE_PRIVADA && -f $LLAVE_PUBLICA ]] ||
        falla "faltan las llaves de identidad en services/usuarios/llaves/ (scripts/generar-llaves-identidad.sh)"
fi
if quiere gateway; then
    [[ -f $CERT && -f $CERT_LLAVE ]] ||
        falla "falta el certificado del Gateway en services/gateway/certs/ (CERT_IPS=\"<IP del servidor>\" scripts/generar-certs.sh)"
fi

# ---- Cluster -------------------------------------------------------------------

command -v "${KC[0]}" >/dev/null 2>&1 || falla "no se encontró ${KC[*]} (o usa KUBECTL=\"sudo kubectl\")"
"${KC[@]}" get namespace "$NS" >/dev/null 2>&1 ||
    falla "no existe el namespace $NS o no hay acceso al cluster (kubectl apply -f k8s/namespace.yaml)"

# Los valores pasan por archivos temporales que solo lee el usuario, nunca
# por la línea de comandos (ahí los vería cualquiera con ps).
umask 077
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# aplicar: crea o actualiza el objeto que llega por la entrada estándar.
aplicar() {
    "${KC[@]}" apply -f - | sed 's/^/  /'
}

# secreto NOMBRE CLAVE=valor...: Secret genérico con esas variables.
secreto() {
    local nombre=$1
    shift
    printf '%s\n' "$@" >"$TMP/$nombre.env"
    "${KC[@]}" create secret generic "$nombre" -n "$NS" \
        --from-env-file="$TMP/$nombre.env" --dry-run=client -o yaml | aplicar
}

# secreto_archivos NOMBRE CLAVE=ruta...: Secret con el contenido de archivos.
secreto_archivos() {
    local nombre=$1 par args=()
    shift
    for par in "$@"; do args+=(--from-file="$par"); done
    "${KC[@]}" create secret generic "$nombre" -n "$NS" "${args[@]}" --dry-run=client -o yaml | aplicar
}

# URLs que el compose arma con las credenciales, con los nombres de los
# Services del cluster (los mismos del compose).
url_pg() { # url_pg PREFIJO HOST
    printf 'postgresql+psycopg://%s:%s@%s:5432/%s' "$(v "$1_DB_USER")" "$(v "$1_DB_PASSWORD")" "$2" "$(v "$1_DB_NAME")"
}
url_mongo() {
    printf 'mongodb://%s:%s@mongo:27017/%s?authSource=admin' "$(v MONGO_USER)" "$(v MONGO_PASSWORD)" "$(v MONGO_DB)"
}
url_rabbit() {
    printf 'amqp://%s:%s@rabbitmq:5672/' "$(v RABBITMQ_USER)" "$(v RABBITMQ_PASSWORD)"
}

echo "Namespace $NS, variables de $ENV"

# ---- apps (T4-04, Misael) ------------------------------------------------------
if quiere apps; then
    echo "apps:"
    secreto usuarios-env \
        "DATABASE_URL=$(url_pg USUARIOS postgres-usuarios)" \
        "JWT_SECRET=$(v JWT_SECRET)" \
        "TOKEN_DESDE_ORQUESTADOR=$(v TOKEN_ORQUESTADOR_USUARIOS)" \
        "ADMIN_EMAIL=$(v ADMIN_EMAIL)" \
        "ADMIN_PASSWORD=$(v ADMIN_PASSWORD)"
    secreto orquestador-env \
        "TOKEN_HACIA_USUARIOS=$(v TOKEN_ORQUESTADOR_USUARIOS)" \
        "TOKEN_HACIA_PAGOS=$(v TOKEN_ORQUESTADOR_PAGOS)" \
        "TOKEN_HACIA_MOTOR=$(v TOKEN_ORQUESTADOR_MOTOR)"
    secreto admin-env \
        "RABBITMQ_URL=$(url_rabbit)"
    secreto motor-env \
        "MONGO_URI=$(url_mongo)" \
        "TOKEN_DESDE_ORQUESTADOR=$(v TOKEN_ORQUESTADOR_MOTOR)" \
        "TOKEN_HACIA_PAGOS=$(v TOKEN_MOTOR_PAGOS)"
    # OPENF1_API_KEY puede ir vacía: el histórico de OpenF1 es gratis.
    secreto ingestor-env \
        "MONGO_URI=$(url_mongo)" \
        "RABBITMQ_URL=$(url_rabbit)" \
        "OPENF1_API_KEY=$(v OPENF1_API_KEY)"
    # La llave privada solo la monta Usuarios; la pública no es secreta y va
    # en un ConfigMap para el Orquestador y el Motor.
    secreto_archivos identidad-privada "identidad_llave_privada=$LLAVE_PRIVADA"
    "${KC[@]}" create configmap identidad-publica -n "$NS" \
        --from-file="identidad.pub=$LLAVE_PUBLICA" --dry-run=client -o yaml | aplicar
fi

# ---- datos (T4-02, Tomás) ------------------------------------------------------
# Las imágenes oficiales leen estas variables al crear la base por primera vez.
if quiere datos; then
    echo "datos:"
    secreto postgres-usuarios \
        "POSTGRES_USER=$(v USUARIOS_DB_USER)" \
        "POSTGRES_PASSWORD=$(v USUARIOS_DB_PASSWORD)" \
        "POSTGRES_DB=$(v USUARIOS_DB_NAME)"
    secreto mongo \
        "MONGO_INITDB_ROOT_USERNAME=$(v MONGO_USER)" \
        "MONGO_INITDB_ROOT_PASSWORD=$(v MONGO_PASSWORD)" \
        "MONGO_INITDB_DATABASE=$(v MONGO_DB)"
    secreto rabbitmq \
        "RABBITMQ_DEFAULT_USER=$(v RABBITMQ_USER)" \
        "RABBITMQ_DEFAULT_PASS=$(v RABBITMQ_PASSWORD)"
fi

# ---- pagos (T4-05, Guillermo) --------------------------------------------------
if quiere pagos; then
    echo "pagos:"
    secreto pagos-env \
        "DATABASE_URL=$(url_pg PAGOS postgres-pagos)" \
        "TOKEN_DESDE_ORQUESTADOR=$(v TOKEN_ORQUESTADOR_PAGOS)" \
        "TOKEN_DESDE_MOTOR=$(v TOKEN_MOTOR_PAGOS)"
    # Sin tokens de servicio: el consumidor no recibe ni hace llamadas HTTP.
    secreto pagos-consumer-env \
        "DATABASE_URL=$(url_pg PAGOS postgres-pagos)" \
        "RABBITMQ_URL=$(url_rabbit)"
    secreto postgres-pagos \
        "POSTGRES_USER=$(v PAGOS_DB_USER)" \
        "POSTGRES_PASSWORD=$(v PAGOS_DB_PASSWORD)" \
        "POSTGRES_DB=$(v PAGOS_DB_NAME)"
fi

# ---- gateway (T4-04g) ------------------------------------------------------------
# Solo el certificado y su llave, como en el compose: la CA (ca.key) firma
# certificados y no entra al cluster.
if quiere gateway; then
    echo "gateway:"
    secreto_archivos gateway-tls "polebet.crt=$CERT" "polebet.key=$CERT_LLAVE"
fi

echo
echo "Listo. Si los pods ya estaban corriendo, reinícialos para que lean los valores nuevos:"
echo "  ${KC[*]} rollout restart deploy -n $NS"
