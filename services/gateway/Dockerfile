# API Gateway (T2-01). Nginx como única entrada de jugadores y administrador.
FROM nginx:1.27-alpine

# conf.d/ se incluye dentro del bloque http; polebet/ lo incluye nginx.conf dentro del server.
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY limites-zonas.conf /etc/nginx/conf.d/limites-zonas.conf
COPY endurecimiento.conf /etc/nginx/conf.d/endurecimiento.conf
COPY rutas.conf admin.conf /etc/nginx/polebet/

EXPOSE 80 443
