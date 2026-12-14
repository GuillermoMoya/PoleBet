# C4 — Evidencia en Kubernetes (k3s de un nodo)

La misma prueba del [antes](../antes/README.md) y el [después](../despues/README.md) de Compose, repetida en
Kubernetes con `scripts/correr_c4_k8s.sh`. Se tomó el 2026-12-13 (horas en UTC en las tablas, como en los logs)
en un k3s de un nodo propio, como la evidencia local del C1 y del Gateway. Cómo repetirla en el cluster del
equipo está en la [última sección](#repetirla-en-el-cluster-del-equipo); el después ya se corrió allá:
[`../k8s/`](../k8s/README.md).

## Qué se desplegó

- **Cluster:** k3s v1.31.4 de un nodo, en Docker (`rancher/k3s:v1.31.4-k3s1`), con el ServiceLB de k3s
  publicando el Gateway.
- **Manifiestos:** los de `main` en `e0c6c45`, aplicados en el orden de `k8s/README.md`, con las NetworkPolicy
  de `k8s/red/`. Incluyen Pagos con 3 réplicas (C1) y el Gateway con los upstreams del D1.
- **Secrets:** creados con `scripts/k8s-secretos.sh` (T4-03).
- **Imágenes del "después":** las publicadas en Docker Hub (`polebet2e/polebet-*:p4`). Ya traen el breaker:
  se publicaron el 2026-12-13 a las 22:08 UTC, después del merge del #73.
- **Imágenes del "antes":** el Orquestador y el Motor construidos desde `061108d`, que es `main` justo antes del
  #73 (código idéntico, sin `internal/circuito`), con la etiqueta `p4-sin-breaker`. El resto, igual.

`salidas/estado-inicial.txt` de cada fase muestra qué imagen corría cada pod. En el antes no hay ninguna línea
`circuito` en los logs; en el después, sí.

## Cómo se cuelga Pagos en Kubernetes

En Compose se usó `docker pause`. En Kubernetes eso exige entrar al nodo, así que el script hace lo
equivalente con objetos del cluster (`MODO=colgado`, el valor por defecto):

1. Antes de empezar, crea el pod `c4-pagos-colgado` con la misma imagen de Pagos. Abre el puerto 8000 y nunca
   atiende: el kernel acepta la conexión, pero nadie responde.
2. En el segundo 20 le pone la etiqueta `app=pagos` y baja el Deployment `pagos` a 0. El Service y la
   NetworkPolicy de Pagos lo tratan como Pagos, así que el Orquestador y el Motor le llegan y esperan su
   timeout completo.
3. En el segundo 80 devuelve Pagos a sus 3 réplicas, espera a que estén listas (unos 8 s) y borra el pod
   colgado.

`MODO=caido` hace solo `kubectl scale deploy pagos --replicas=0`, como dice el roadmap: el Service se queda sin
endpoints y las llamadas fallan rápido. Es el caso menos costoso, por eso la evidencia usa el colgado.

## Comandos

```bash
KUBECTL="docker run --rm -i --network k3s-prueba -v $HOME/.kube:/root/.kube:ro alpine/k8s:1.31.4 kubectl"
export KUBECTL                                # kubectl desde Docker; en el servidor, KUBECTL="sudo kubectl"

# Antes: Orquestador y Motor sin breaker (imágenes de 061108d)
kubectl -n polebet set image deploy/orquestador orquestador=polebet2e/polebet-orquestador:p4-sin-breaker
kubectl -n polebet set image deploy/motor motor=polebet2e/polebet-motor:p4-sin-breaker
CARPETA=k8s-local BASE_URL=https://localhost:8443 scripts/correr_c4_k8s.sh antes

# Después: las imágenes publicadas, con breaker
kubectl -n polebet rollout undo deploy/orquestador
kubectl -n polebet rollout undo deploy/motor
CARPETA=k8s-local BASE_URL=https://localhost:8443 scripts/correr_c4_k8s.sh despues

# Gráficas
docker run --rm -v "$PWD:/repo" -w /repo python:3.12-slim \
  sh -c "pip install -q matplotlib && python scripts/graficar_c4.py documentation/prototipo4/c4-circuit-breaker/k8s-local"
```

Las imágenes `p4-sin-breaker` no se publicaron en Docker Hub: en este cluster de un nodo se cargaron directo
en containerd (`docker save ... | docker exec -i k3s-prueba ctr -n k8s.io images import -`), con
`imagePullPolicy: IfNotPresent` solo durante el antes.

## Resultado

| Medida | Antes | Después |
|---|---|---|
| p95 `GET /api/billetera` | **9,61 s** | **29 ms** |
| p95 `POST /api/billetera/compras` | **9,62 s** | 183 ms (ver abajo) |
| p95 con el circuito abierto (billetera / compra) | 9,62 s / 9,62 s | **65 ms / 69 ms** |
| p95 `GET /api/posiciones` (no depende de Pagos) | 20,3 ms, 0 % de fallos | 22,7 ms, 0 % de fallos |
| Peticiones en vuelo Gateway → Orquestador (máx.) | **114** | **30** |
| Conexiones Orquestador → Pagos (máx.) | 108 | 30 |
| Usuarios virtuales de k6 (máx.) | 115 | 36 |
| Iteraciones descartadas por k6 | 76 | 8 |
| Fallos (billetera / compra) | 40,6 % / 44,0 % | 55,1 % / 55,2 % |
| Cortes del WebSocket | 0 | 0 |

Los números del antes y del después son casi los mismos que en Compose: la falla y el arreglo no dependen de
dónde corre el sistema.

- **"Con el circuito abierto"** cuenta las peticiones que terminaron entre el segundo siguiente a la apertura y
  la vuelta de Pagos (en el antes, desde 5 s después de la pausa). Es el criterio del roadmap: con el circuito
  abierto, el 503 llega en menos de 100 ms.
- **El p95 de compra (183 ms)** es más alto que el de billetera porque solo hay 241 compras: el 5 % más lento
  son 12 peticiones, y caen ahí las que estaban en curso antes de que el circuito se abriera (3 s cada una). Con
  el circuito abierto, el p95 de compra es 69 ms.
- **La tasa de fallos sube**, igual que en Compose: el circuito responde 503 de inmediato a todo lo que llega con
  Pagos caído. La explicación está en la sección 5 del [README del escenario](../README.md).

Línea de tiempo del después (`despues/salidas/linea-de-tiempo.txt` y los logs):

| Hora (UTC) | Segundo | Qué pasa |
|---|---|---|
| 01:31:41 | 0 | Arranca la carga |
| 01:32:02 | 21 | El pod colgado recibe `app=pagos` y `pagos` baja a 0 |
| 01:32:10 | 29 | Orquestador: `cerrado -> abierto` |
| 01:32:35 | 54 | Motor: `cerrado -> abierto` (sus workers consultan cada 5 s) |
| 01:32:40 | 59 | Orquestador: `abierto -> semiabierto`; la llamada de prueba espera 3 s… |
| 01:32:43 | 62 | …y falla: `semiabierto -> abierto` |
| 01:33:01 | 80 | `pagos` vuelve a 3 réplicas |
| 01:33:10 | 89 | Pagos listo; se borra el pod colgado. Motor: `abierto -> semiabierto -> cerrado` |
| 01:33:14 | 93 | Orquestador: `abierto -> semiabierto -> cerrado`, **4 s** después de que Pagos volvió |
| 01:33:43 | 122 | Termina la carga |

**Diferencia con Compose: Pagos tarda unos 5 s en colgarse.** Al bajar `pagos` a 0, cada pod corre su
`preStop` de 5 s (C1) antes de detenerse, y las conexiones que el Orquestador ya tenía abiertas con ellos
siguen funcionando ese tiempo. Por eso las curvas empiezan a separarse en el segundo ~26 y no en el 21.

![p95 de la billetera por segundo](c4-latencia.png)

![Peticiones en vuelo](c4-en-vuelo.png)

## Repetirla en el cluster del equipo

Con `CARPETA` sin definir, las salidas van a `c4-circuit-breaker/k8s/`. El antes necesita el Orquestador y el
Motor **sin** breaker, y las imágenes `p4` ya lo traen. Con varios nodos, cada nodo descarga la imagen, así que
la versión sin breaker se publica con otra etiqueta. Hace falta `docker login` con la cuenta `polebet2e`:

```bash
git worktree add /tmp/polebet-sin-breaker 061108d
(cd /tmp/polebet-sin-breaker && ETIQUETA=p4-sin-breaker scripts/publicar-imagenes.sh orquestador motor)
git worktree remove /tmp/polebet-sin-breaker

kubectl -n polebet set image deploy/orquestador orquestador=polebet2e/polebet-orquestador:p4-sin-breaker
kubectl -n polebet set image deploy/motor motor=polebet2e/polebet-motor:p4-sin-breaker
kubectl -n polebet rollout status deploy/orquestador deploy/motor
BASE_URL=https://<IP_SERVIDOR> scripts/correr_c4_k8s.sh antes

kubectl -n polebet rollout undo deploy/orquestador
kubectl -n polebet rollout undo deploy/motor
kubectl -n polebet rollout status deploy/orquestador deploy/motor
BASE_URL=https://<IP_SERVIDOR> scripts/correr_c4_k8s.sh despues
```

- Sin la cuenta `polebet2e` se puede correr solo el después: el antes ya está en Compose y en este k3s.
  `scripts/graficar_c4.py documentation/prototipo4/c4-circuit-breaker/k8s` grafica las fases que encuentre.
- El script avisa si el log no cuadra con la fase: breaker en el antes, o sin breaker en el después.
- Si el Orquestador tiene varias réplicas (D1), los logs traen el pod de cada línea y cada réplica abre su
  propio circuito. El contador Orquestador → Pagos mide una sola réplica; el de Gateway → Orquestador las ve
  todas.
- k6 corre en Docker en la máquina desde donde se lanza el script, y entra por `BASE_URL`. La prueba manda unas
  17 peticiones/s, debajo del límite de 50/s por IP del Gateway (S5).
