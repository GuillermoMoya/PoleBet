# T4-14: pruebas de desempeño con todo integrado

Cluster k3s de 4 nodos (Tailscale), con D1 (Gateway con `least_conn`, Orquestador en 3 réplicas), C1 (Pagos en 3 réplicas)
y D2 (Linkerd en orquestador, usuarios, motor, pagos y admin). Prueba de Michael para D1 (`scripts/carga_d1.js`, rama
`p4/load-balancer`): billetera, calendario de eventos y apuesta de un jugador (`jugador-d1@prueba.com`), 30 s por nivel,
desde un laptop por Tailscale (`https://100.77.200.64`). Se subió `api_req` del S5 a 5000 r/s durante la prueba y se
devolvió a 50 r/s al terminar. Evento y mercado de prueba creados con `scripts/seed_evento_prueba.py` dentro del pod de Pagos.

Resultados en [`resultados/`](resultados/): un `.json` y un `.log` por nivel, y `top-N.txt` (`kubectl top pod`) y `pods-N.txt`
(estado y reinicios) tomados al final de cada nivel.

| Usuarios | Peticiones | req/s | p95 total | p95 billetera | p95 eventos | p95 apuesta | Fallos |
|---|---|---|---|---|---|---|---|
| 50 | 3400 | 106 | 214 ms | 135 ms | 130 ms | 255 ms | 0 % |
| 100 | 6262 | 197 | 376 ms | 232 ms | 358 ms | 546 ms | 0 % |
| 200 | 10189 | 317 | 512 ms | 380 ms | 444 ms | 743 ms | 0 % |
| 400 | 9322 | 277 | 1840 ms | 1606 ms | 1596 ms | 2219 ms | 0 % |

![Curva de rendimiento](img/curva-rendimiento.png)
![p95 por operación](img/p95-por-operacion.png)

## Análisis

- **La rodilla está entre 200 y 400 usuarios.** Hasta 200 la capacidad crece (317 req/s, p95 512 ms). A 400 baja a 277 req/s y el
  p95 se triplica (1,8 s): más usuarios no dan más trabajo.
- **`usuarios` NO es el cuello de botella.** En la primera corrida (400 usuarios) era el pod con más CPU (868 m, una réplica), así
  que se probó la hipótesis: se repitió el nivel de 400 usuarios (40 s) con `usuarios` en 1 y en 2 réplicas
  ([`cuello/`](cuello/)). El rendimiento no mejoró: **321 req/s y p95 1202 ms con 1 réplica, 310 req/s y p95 1271 ms con 2**
  (diferencia dentro del ruido). Escalar el componente con más CPU no movió la curva, así que el límite está en otra parte.
- **Dónde está el límite (lectura de `kubectl top` a media carga, sin perfilar).** Con 400 usuarios, los consumidores principales
  son los 3 pods de Pagos (950 a 1144 m el más cargado), `postgres-pagos` (861 m), el Orquestador (647 m) y Usuarios (1185 m).
  El nodo `jarvis` (Gateway, Postgres, Mongo, RabbitMQ y otros) estuvo al 48 % de CPU con 1 réplica de Usuarios y al 82 % en la corrida con 2, y `kali` está al 73 %
  de memoria. La explicación más probable es la suma de Pagos con su base de datos y la saturación de `jarvis`, pero **no se
  verificó** (habría que escalar Pagos o mover `postgres-pagos` a otro nodo y repetir). El generador de carga (un laptop por
  Tailscale) también puede estar limitando.
- **Variabilidad.** El mismo nivel de 400 usuarios dio 277 req/s con p95 1840 ms (30 s, primera serie) y 321 req/s con p95 1202 ms
  (40 s, serie del cuello). Con un cluster compartido, una sola corrida por nivel no permite comparar diferencias del 10 al 15 %.
- **Sin errores:** 0 % de `http_req_failed` y ningún 429 en los cuatro niveles (con el límite subido). El único reinicio de pods fue
  el de `ingestor`, anterior a la prueba.
- **Límites de la prueba.** Un solo usuario de prueba compartido por todos los VUs, 30 s por nivel, un laptop como generador de
  carga por la red Tailscale (la red y el laptop pueden limitar el nivel de 400) y un cluster compartido con el equipo. Sin
  repetición de cada nivel, así que las diferencias pequeñas son ruido. No se comparó contra una corrida sin D1 y D2 en el mismo
  cluster; los resultados de D1 de Michael en Compose (`resultados/d1/` en `p4/load-balancer`) son de otra infraestructura.

## Metodología

1. Cluster k3s de 4 nodos por Tailscale (`jarvis` control-plane, `fedora`, `kali`, `cosqmint-desktop`), con Gateway
   (`least_conn`), Orquestador y Pagos en 3 réplicas y Linkerd en los 5 Deployments de aplicación.
2. Generador: `k6` (`scripts/carga_d1.js` de la rama `p4/load-balancer`) desde un laptop, `--insecure-skip-tls-verify`.
3. Niveles de 50, 100, 200 y 400 usuarios virtuales, 30 s cada uno, 10 s de pausa entre niveles. Un usuario de prueba para
   todos los VUs; cada iteración consulta billetera, eventos/mercados y apuesta en el mercado de prueba.
4. Zona `api_req` del S5 subida a 5000 r/s para que el limitador no tape el desempeño, y devuelta a 50 r/s al terminar.
5. Métricas: `http_reqs`, `http_req_duration` (p95), duraciones por operación y `http_req_failed` de k6; `kubectl top pod` y
   `kubectl top node` al final de cada nivel. Prueba del cuello: 400 usuarios, 40 s, con `usuarios` en 1 y en 2 réplicas.

## Conclusiones

- Con D1, C1 y D2 integrados el sistema sostiene hasta ~200 usuarios virtuales con p95 de ~0,5 s y sin errores; el máximo
  observado fue ~320 req/s.
- Por encima de 200 usuarios ya no sube la capacidad y la latencia se multiplica: es la rodilla de la curva, y a 400 usuarios el
  p95 pasa de 1 s.
- El cuello no es el servicio de Usuarios. Lo más probable es Pagos y su Postgres en un nodo ya cargado, pendiente de verificar.
- Limitaciones: un solo usuario de prueba, 30 a 40 s por corrida, sin repeticiones, generador remoto y cluster compartido.
  No se midió el mismo cluster sin D1 y D2 para aislar el aporte de cada uno.
