# Seguridad S3 — Network Segmentation en Kubernetes (T4-13.3)

**Dueño:** Tomás
**Patrón del P3:** Network Segmentation
**Rama:** `p4/k8s-base`

Los cinco escenarios de seguridad del P3 siguen cumpliéndose tras migrar a Kubernetes.
El S3 solo lleva **evidencia después**: el "antes" es el del P3 (el sistema ya
segmentado en Compose), congelado en el tag `p3-final`
([`documentation/prototipo3/escenario-3-segmentacion/despues/`](../../../prototipo3/escenario-3-segmentacion/despues/evidencia-despues.md)).

## Qué cambia en Kubernetes

Las redes Docker `internal: true` se reemplazan por **NetworkPolicy con default deny**,
que hace cumplir el controlador de k3s ([`k8s/red/`](../../../../k8s/red/README.md)).

**Cambia lo que se ve.** En Compose el nombre del destino segmentado no resolvía
(`bad address`); en Kubernetes CoreDNS resuelve todos los Services y es la NetworkPolicy
la que corta la conexión, así que el bloqueo se ve como un **timeout**, no como un error
de resolución.

## Puntos de control

Esta evidencia se repite en tres puntos (el PC3 es la que va al documento):

- **PC1:** sistema completo en Kubernetes (tras la tanda 1 de merges).
- **PC2:** tras cada merge que agrega pods, puertos o etiquetas (`p4/replicacion-pagos`,
  `p4/load-balancer`, `p4/service-mesh`).
- **PC3:** al final, tras `p4/service-mesh`.

Linkerd (D2) necesita sus puertos abiertos; se confirma que la malla no rompe la
segmentación.

Evidencia y comandos: [`evidencia-despues.md`](evidencia-despues.md).
