# Gateway (T4-04g) — prueba en un k3s de un nodo (local, 9 de diciembre)

> **No es un punto de control oficial.** Prueba hecha por Guillermo en un k3s de un nodo dentro de WSL2
> (Ubuntu 24.04), para validar los manifiestos del Gateway antes del PR. El PC1 oficial (y el "después"
> del S1, S2 y S5 que tocan al Gateway) se corre en el cluster del equipo. Complementa la prueba local
> del S2 de Daniel (`documentation/prototipo4/seguridad/s2-reverse-proxy/prueba-local/`), que no pudo
> desplegar el Gateway porque aún no existían sus manifiestos.

## Montaje

- k3s `v1.37.3+k3s1`, un nodo (`desktop-7nsehoj`, etiquetado `polebet/nodo=servidor`), `--disable traefik`.
- Desplegado: `namespace`, `k8s/red/`, el Gateway (`k8s/apps/gateway/`) y Pagos (para tener un backend
  real detrás). Secret `gateway-tls` de prueba (certificado autofirmado con la IP del nodo en el SAN) y
  ConfigMap `gateway-nginx` generado desde `services/gateway/*.conf`.
- Imagen: la publicada `polebet2e/polebet-gateway:p4`.

## Resultados (todo verificado en vivo)

### Exposición (decisiones 5 y 6; invariante del S2)

```
$ kubectl -n polebet get svc gateway gateway-interno
NAME              TYPE           CLUSTER-IP      EXTERNAL-IP    PORT(S)
gateway           LoadBalancer   10.43.150.130   172.20.20.50   80:30344/TCP,443:32435/TCP
gateway-interno   ClusterIP      10.43.87.173    <none>         8080/TCP

$ kubectl -n polebet get svc -o custom-columns=NOMBRE:.metadata.name,TIPO:.spec.type
gateway           LoadBalancer
gateway-interno   ClusterIP
pagos             ClusterIP
postgres-pagos    ClusterIP
```

El único Service que sale del cluster es `gateway` (LoadBalancer, 80/443); `gateway-interno` es ClusterIP
en 8080. El pod `svclb-gateway-*` publica 80/443 en el nodo.

### Escenario 1 (canal seguro) y escenario 2 (reverse proxy)

```
# /health por el 8080 interno (desde el pod)
{"estado":"ok","servicio":"gateway"}

# 80 -> 301 a HTTPS
HTTP/1.1 301 Moved Permanently
Location: https://127.0.0.1/algo

# 443 responde y la cabecera Server no revela la versión
HTTP/1.1 200 OK
Server: nginx

# el server del 8080 NO incluye admin.conf: /api/admin/ no llega a Admin por HTTP plano
GET http://127.0.0.1:8080/api/admin/health  ->  HTTP/1.1 500 (cae en /api -> upstream inexistente, no a Admin)
```

### Nginx parametrizado para Kubernetes (M1/M2)

```
$ kubectl -n polebet exec deploy/gateway -- nginx -T | grep -E 'resolver|set \$'
resolver kube-dns.kube-system.svc.cluster.local valid=10s;
set $admin       http://admin.polebet.svc.cluster.local:8003;
set $front       http://front.polebet.svc.cluster.local:3000;
set $motor       http://motor.polebet.svc.cluster.local:8080;
set $orquestador http://orquestador.polebet.svc.cluster.local:8081;
set $usuarios    http://usuarios.polebet.svc.cluster.local:8001;
```

El mismo `.conf` que en Compose, con el resolver y los nombres completos del cluster resueltos por
`envsubst` desde el ConfigMap. El Gateway arrancó `1/1` aunque los backends (Orquestador, Usuarios…) no
estuvieran desplegados, gracias al patrón `set $var` + `resolver`.

## Limitaciones de esta prueba

- El rate limiting del S5 (IP real del cliente con `externalTrafficPolicy: Local`) se comprueba en el PC1
  oficial, con carga y leyendo el log del Gateway; aquí solo se validó el enrutamiento y la exposición.
- La redirección y el `Server: nginx` se vieron desde dentro del pod; por la IP del nodo se confirman en
  el cluster del equipo con la CA real.
