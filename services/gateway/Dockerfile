# API Gateway (T2-01). Nginx como única entrada de jugadores y administrador.
FROM nginx:1.27-alpine

# P4 (M1/M2): los .conf son plantillas. Al arrancar, el entrypoint de la imagen
# oficial pasa /etc/nginx/templates/**/*.template por envsubst y deja el
# resultado en /etc/nginx/conf.d/ con la misma estructura de carpetas:
#   default.conf, limites-zonas.conf, endurecimiento.conf  -> nivel http
#   polebet/rutas.conf, polebet/admin.conf                 -> los incluye nginx.conf
#                                                             dentro de cada server
# conf.d/*.conf no entra en subcarpetas, así que rutas y admin no quedan a nivel http.
#
# Solo se sustituyen las variables GATEWAY_*; las de Nginx ($host…) quedan igual.
# Los valores por defecto son los de Docker Compose. Kubernetes los cambia en
# k8s/apps/gateway/deployment.yaml (y monta las plantillas desde un ConfigMap).
ENV NGINX_ENVSUBST_FILTER=^GATEWAY_ \
    GATEWAY_RESOLVER=127.0.0.11 \
    GATEWAY_SUFIJO_DNS=""

# La configuración por defecto de la imagen no se usa: default.conf sale de nginx.conf.
RUN rm -f /etc/nginx/conf.d/default.conf

COPY nginx.conf /etc/nginx/templates/default.conf.template
COPY limites-zonas.conf /etc/nginx/templates/limites-zonas.conf.template
COPY endurecimiento.conf /etc/nginx/templates/endurecimiento.conf.template
COPY rutas.conf /etc/nginx/templates/polebet/rutas.conf.template
COPY admin.conf /etc/nginx/templates/polebet/admin.conf.template

# 8080 es interno (SSR del Front y healthcheck): Compose no lo publica y en
# Kubernetes va en el Service gateway-interno, nunca en el LoadBalancer.
EXPOSE 80 443 8080
