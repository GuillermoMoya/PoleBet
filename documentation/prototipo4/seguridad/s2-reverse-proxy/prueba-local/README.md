# Prueba local del S2 (no es un punto de control oficial)

Se hizo el mar 8 de diciembre en la laptop de Daniel: k3s de un nodo con Linkerd
edge-26.12.1 (de la T4-08). Los manifiestos son los de `main` en `7eaafb9`, con
`p4/k8s-apps` (#64) y `p4/k8s-base` (#65) ya mergeados, y no se modificaron.
**No reemplaza al PC1, al PC2 ni al PC3**, que se corren en el cluster del equipo.

## Qué faltó para desplegar

| Falta | Efecto |
|---|---|
| Manifiestos del Gateway (`k8s/apps/gateway/`, T4-04g, Guillermo) | No hay Service `gateway` ni `gateway-interno`, y no hay entrada por 80/443. Las pruebas 3, 4, 5, 6b y 7 no se pueden correr |
| `scripts/k8s-secretos.sh` (T4-03, William) | No hay Secrets `admin-env`, `usuarios-env` ni de las bases. Admin, Usuarios, Orquestador, Motor, Ingestor y las bases con Secret no arrancan (`CreateContainerConfigError`). No se inventaron Secrets |
| Aplicar los manifiestos al k3s local | No se aplicaron: el `kubectl apply` real (etiqueta `polebet/nodo=servidor` en el nodo y namespace `polebet`) quedó bloqueado por los permisos de esta sesión. Queda para que Daniel lo autorice o para el PC1 |

Las imágenes sí existen en Docker Hub (`polebet2e/polebet-{admin,front,gateway}:p4`
responden 200).

## Qué se pudo comprobar

| Archivo | Prueba del README | Resultado |
|---|---|---|
| [`01-manifiestos-main-dry-run.txt`](01-manifiestos-main-dry-run.txt) | 1, sobre los manifiestos (`kubectl apply --dry-run=client`) | Los 12 Services de `main` son `ClusterIP` (6 con IP virtual y 6 headless). `admin` está en el 8003. Ningún Deployment ni StatefulSet usa `hostNetwork` ni `hostPort`. Están las NetworkPolicy `default-deny-ingress` y `admin` |
| [`02-servicios-cluster-local.txt`](02-servicios-cluster-local.txt) | 1 y 8, sobre el cluster vivo | En `linkerd` y `linkerd-viz` todo es `ClusterIP`. Ningún `NodePort` ni `LoadBalancer` en el cluster, y ningún pod con `hostNetwork` ni `hostPort` |

## Qué queda para el PC1

Todas las pruebas del [README](../README.md) contra el sistema completo: la 1 con el
Service `gateway` (`LoadBalancer` 80/443) y `gateway-interno`, y de la 2 a la 7, más
la tabla "Pendientes del Gateway".
