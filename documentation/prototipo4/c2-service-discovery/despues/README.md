# C2 Service Discovery — evidencia después (Kubernetes)

Se toma en el cluster k3s, con el sistema completo en el namespace `polebet` (después de la tanda 1 de merges).
Los comandos son los de la sección 7.2 del Laboratorio 8. No hace falta agregar código ni endpoints de prueba.

## Cómo correrla

Desde la raíz del repo, con `kubectl` apuntando al cluster:

```bash
GATEWAY=https://<IP del servidor> documentation/prototipo4/c2-service-discovery/despues/evidencia.sh
# En Windows (Git Bash):
CURL_OPTS=--ssl-no-revoke GATEWAY=https://<IP del servidor> documentation/prototipo4/c2-service-discovery/despues/evidencia.sh
```

El script guarda cada salida en `salidas/` y al final deja el Orquestador con las réplicas que tenía. Para las
capturas de pantalla, el paso 6 se ve mejor a mano con dos terminales (abajo).

Si las NetworkPolicy de `k8s/red/` no le dejan el DNS a un pod sin etiqueta dentro de `polebet`, correrlo con
`DEBUG_NS=default`: el pod de prueba va en otro namespace y los nombres se consultan completos
(`orquestador.polebet.svc.cluster.local`).

## Los comandos y lo que se espera ver

| # | Comando | Se espera | Qué muestra |
|---|---|---|---|
| 1 | `kubectl get pods -l app=orquestador -o wide` y `kubectl get svc orquestador orquestador-headless` | 1 pod; el Service con una `CLUSTER-IP` y el headless con `None` | Nombre estable y registro |
| 2 | `kubectl run debug --image=busybox:1.36 --restart=Never -- sleep 600` | Pod `debug` en `Running` | Un cliente cualquiera dentro del cluster |
| 3 | `kubectl exec debug -- nslookup orquestador` | **Una** IP: la `CLUSTER-IP` del Service | Quien llama usa el nombre, sin conocer los pods |
| 4 | `kubectl scale deploy orquestador --replicas=3` y `kubectl get endpoints orquestador` | De 1 a **3** IPs en los endpoints, sin tocar nada más | Las instancias nuevas se registran solas |
| 5 | `kubectl exec debug -- nslookup orquestador-headless` | **Tres** IPs, una por pod listo | Lo que resuelve el `upstream` del Gateway (D1) |
| 6 | Bucle de `curl` por el Gateway + `kubectl delete pod <un orquestador>` | Todas las respuestas `400`; ningún `502`/`503`/`504`/`000`. En el watch, la IP del pod borrado sale y la del reemplazo entra cuando pasa su readiness | La instancia caída se retira sola y el cliente no lo nota |

### El paso 6 a mano, para la captura

Terminal 1, el registro en vivo:

```bash
kubectl get endpointslices -n polebet -l kubernetes.io/service-name=orquestador -o wide -w
```

Terminal 2, tráfico por el Gateway (cuerpo inválido a propósito: el Orquestador responde 400 sin llamar a
otros servicios):

```bash
while true; do
  curl -s -o /dev/null -w '%{http_code}\n' --cacert services/gateway/certs/ca.crt \
    -X POST -d 'x' https://<IP del servidor>/api/registro
  sleep 0.2
done
```

Terminal 3:

```bash
kubectl delete pod -n polebet <nombre de un pod del orquestador>
kubectl get pods -n polebet -l app=orquestador -w
```

Se toma captura de las tres: la IP que sale y entra en la terminal 1, y la terminal 2 sin un solo código
distinto de 400.

## Comparación con el antes

| | Antes (Compose) | Después (Kubernetes) |
|---|---|---|
| Réplicas | `--scale` falla por `container_name` | `kubectl scale` las crea y se registran solas |
| Instancia caída | El Gateway sigue mandándole tráfico: 502 | Sale del EndpointSlice: 0 errores con 3 réplicas |
| Recuperación | Manual (`docker start`) | Automática: el ReplicaSet crea el reemplazo y entra al pasar su readiness |
| Cambios de configuración | Editar el compose y reiniciar | Ninguno |

## Archivos

| Archivo | Paso |
|---|---|
| `salidas/01-pods-y-services.txt` | 1 |
| `salidas/03-nslookup-service.txt` | 3 |
| `salidas/04-scale-endpoints.txt` | 4 |
| `salidas/05-nslookup-headless.txt` | 5 |
| `salidas/06-endpointslices-watch.txt`, `06-peticiones.txt`, `06-borrado.txt`, `06-resumen.txt` | 6 |

## Qué cambia en las vistas

Para los dueños de cada vista (roadmap, sección "Vistas").

### C&C (Guillermo)

- **Sin componentes nuevos.**
- **Conectores modificados:** todos los conectores entre servicios (Gateway → Orquestador, Usuarios, Motor,
  Admin, Front; Orquestador → Usuarios, Pagos, Motor; Motor → Pagos; Admin → Usuarios) dejan de apuntar a un
  contenedor y pasan a resolverse **por el nombre de un Service**. El nombre es el mismo del compose, así que
  la etiqueta del conector no cambia; lo que cambia es lo que hay detrás.
- **Elemento nuevo de infraestructura:** el registro, formado por **CoreDNS** (resolución de nombres) y los
  **EndpointSlices** (las instancias listas de cada Service). Se puede dibujar como un elemento único,
  "Registro (CoreDNS + EndpointSlices)", al que consultan los conectores.
- **Relación nueva:** el kubelet le pregunta a cada componente por su `/health` (*ping/echo*) y actualiza el
  registro.

### Despliegue (Tomás)

- **Services `ClusterIP`** para Front, Orquestador, Usuarios, Admin, Motor e Ingestor, con los nombres y puertos
  del compose.
- **Services headless** `orquestador-headless` (8081) y `front-headless` (3000).
- **Probes** de readiness y liveness en cada pod de aplicación, contra `/health`.
- Pods de una réplica (Usuarios, Admin, Motor, Ingestor) fijados al nodo servidor con la etiqueta
  `polebet/nodo=servidor`; Orquestador y Front repartidos con `podAntiAffinity`.

### Capas y descomposición (Iván)

- **Sin cambios.** El descubrimiento lo da la plataforma: no hay módulos nuevos ni cambios en el código de
  ningún servicio.
