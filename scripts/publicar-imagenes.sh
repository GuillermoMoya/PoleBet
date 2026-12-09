#!/usr/bin/env bash
# P4 (T4-04): construye y publica en Docker Hub las imágenes que despliega el
# cluster, como en el Laboratorio 8. Con varios nodos cada uno las descarga del
# registro, así que no basta con construirlas en un solo computador.
#
# Son ocho imágenes, una por servicio propio que se despliega (la CLI no se
# despliega). Pagos y Pagos-consumer usan la misma, polebet-pagos:
#   <cuenta>/polebet-<servicio>:<etiqueta>
#
# Ninguna imagen lleva secretos: los Dockerfile solo copian el código (o, en
# los de Go y en el Front, solo lo compilado), nunca el .env, los certificados
# ni las llaves. En el cluster esos van en Secrets (scripts/k8s-secretos.sh,
# T4-03). Por eso los repositorios pueden ser públicos.
#
# Uso, desde la raíz del repo (en Windows, con Git Bash):
#   docker login                                  # una vez, con la cuenta del equipo
#   scripts/publicar-imagenes.sh                  # las ocho
#   scripts/publicar-imagenes.sh orquestador      # solo las que se nombren
#
# Variables opcionales:
#   DOCKERHUB_CUENTA   cuenta de Docker Hub          (por defecto polebet2e)
#   ETIQUETA           etiqueta de las imágenes      (por defecto p4)
#   PLATAFORMA         p. ej. linux/amd64, para construir desde un equipo con
#                      otra arquitectura (Mac con Apple Silicon); usa buildx
#
# Si se cambia la cuenta o la etiqueta, hay que cambiarla también en los
# deployment.yaml de k8s/apps/ (campo image).
set -euo pipefail

cd "$(dirname "$0")/.."

CUENTA="${DOCKERHUB_CUENTA:-polebet2e}"
ETIQUETA="${ETIQUETA:-p4}"
PLATAFORMA="${PLATAFORMA:-}"

TODAS=(front orquestador usuarios admin motor ingestor pagos gateway)

if [ "$#" -gt 0 ]; then
  SERVICIOS=("$@")
else
  SERVICIOS=("${TODAS[@]}")
fi

for s in "${SERVICIOS[@]}"; do
  case " ${TODAS[*]} " in
    *" $s "*) ;;
    *) echo "Servicio desconocido: $s (válidos: ${TODAS[*]})" >&2; exit 1 ;;
  esac
done

command -v docker >/dev/null || { echo "Falta docker en el PATH" >&2; exit 1; }

construir() {
  local servicio="$1" imagen="$2"
  # El Front compila el visor de pista (C#) desde un contexto adicional, igual
  # que additional_contexts en docker-compose.yml.
  local extra=()
  if [ "$servicio" = "front" ]; then
    extra=(--build-context visor=services/visor)
  fi

  if [ -n "$PLATAFORMA" ]; then
    docker buildx build --platform "$PLATAFORMA" "${extra[@]}" \
      -t "$imagen" --push "services/$servicio"
  else
    docker build "${extra[@]}" -t "$imagen" "services/$servicio"
    docker push "$imagen"
  fi
}

for s in "${SERVICIOS[@]}"; do
  imagen="$CUENTA/polebet-$s:$ETIQUETA"
  echo
  echo "==> $imagen"
  construir "$s" "$imagen"
done

echo
echo "Listo. Imágenes publicadas en https://hub.docker.com/u/$CUENTA"
echo "Para que los pods las vuelvan a descargar (imagePullPolicy: Always):"
echo "  kubectl rollout restart deploy -n polebet"
