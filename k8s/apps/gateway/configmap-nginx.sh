#!/usr/bin/env bash
# Crea (o actualiza) el ConfigMap gateway-nginx desde services/gateway/*.conf.
# El Deployment del Gateway lo monta en /etc/nginx/templates.
#
# La fuente son los .conf del repo; el ConfigMap no se edita a mano. Tras cambiar
# un .conf (por ejemplo, subir y luego restaurar un límite en el D1):
#
#   k8s/apps/gateway/configmap-nginx.sh
#   kubectl -n polebet rollout restart deploy/gateway
set -euo pipefail
cd "$(dirname "$0")/../../.."

kubectl create configmap gateway-nginx \
  --namespace polebet \
  --from-file=services/gateway/nginx.conf \
  --from-file=services/gateway/rutas.conf \
  --from-file=services/gateway/admin.conf \
  --from-file=services/gateway/limites-zonas.conf \
  --from-file=services/gateway/endurecimiento.conf \
  --dry-run=client -o yaml | kubectl apply -f -
