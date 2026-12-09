#!/usr/bin/env bash
# Crea el ConfigMap mongo-init desde db/mongo/init/, que el StatefulSet de Mongo
# monta en /docker-entrypoint-initdb.d. Sin esto Mongo arranca sin las colecciones.
#
# La fuente son los archivos de db/mongo/init/; el ConfigMap no se edita a mano.
# Reaplicar tras cambiar esos archivos.
#
#   k8s/datos/configmap-mongo-init.sh

set -euo pipefail

cd "$(dirname "$0")/../.."

kubectl create configmap mongo-init \
  --namespace polebet \
  --from-file=db/mongo/init/ \
  --dry-run=client -o yaml | kubectl apply -f -
