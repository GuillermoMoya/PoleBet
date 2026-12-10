# Vista C&C — Prototipo 4 (T4-16, Guillermo)

> **Borrador.** Punto de partida para la vista de componentes y conectores del P4. Parte de la C&C del
> P3 (`p3_2e`) y le aplica lo que cambia cada escenario. Cada dueño confirma su parte en el `despues/`
> de su escenario; esta vista se integra después de cada merge de la tanda 2 y se cierra el sábado 12.
>
> Estado de lo dibujado: **confirmado** D1 (Load Balancer), C1 (Hot Spare), C2 (Service Discovery) y la
> corrección de OpenF1. **Pendiente de merge** C4 (Circuit Breaker), D2 (Service Mesh) e I1 (Adapter):
> van dibujados como propuesta y se ajustan con lo que entreguen William, Daniel e Iván.

## Diagrama

El fuente Mermaid está en [`vista-cyc.mmd`](vista-cyc.mmd). Estilo arquitectónico: microservicios con
API Gateway y orquestación; una base por servicio; el Gateway como única entrada (S1, S2).

## Elementos (componentes)

| Componente | Tipo | Tecnología | Cambio en el P4 |
|---|---|---|---|
| API Gateway / Reverse Proxy / **Load Balancer** | Orquestación | Nginx | **D1:** reparte con `upstream` + `least_conn` hacia las réplicas del Orquestador y del Front. 1 réplica en el servidor; `LoadBalancer` 80/443 y `gateway-interno` 8080 |
| Front (SPA + SSR) | Presentación | Node | **D1:** 2+ réplicas tras el balanceador; el SSR entra por `gateway-interno:8080` |
| Orquestador | Orquestación | Go | **D1:** 2+ réplicas. **C4:** breaker en sus conectores internos |
| Admin | Orquestación | FastAPI | Sin cambios de componente |
| Usuarios | Lógica | FastAPI | Sin cambios de componente |
| **Pagos (API)** | Lógica | FastAPI | **C1:** 3 réplicas activas (Hot Spare) |
| Pagos-consumer | Lógica | FastAPI | 1 réplica; solo AMQP |
| Motor | Lógica | Go | **C4:** breaker en su cliente de Pagos. 1 réplica (estado en memoria) |
| Ingestor | Lógica | Go | **I1:** Adapter de OpenF1 (`openf1.go`, `normalizar.go`). 1 réplica |
| Broker | Asíncrono | RabbitMQ | Sin cambios |
| PG Usuarios, **PG Pagos**, Redis, MongoDB | Almacenamiento | — | PG Pagos sigue siendo **instancia única** (limitación del C1) |
| Plano de control de Linkerd | Infraestructura | Linkerd | **D2:** nuevo; inyecta sidecars en los servicios de aplicación |

## Relaciones (conectores)

| Conector | Transporta | Cambio en el P4 |
|---|---|---|
| Navegador → Gateway | Todo el tráfico del jugador (HTTPS/WSS) | S1 |
| CLI → Gateway | `/api/admin` (REST/HTTPS) | S2 |
| Front (SSR) → Gateway | Página del usuario | Ahora por `gateway-interno:8080` |
| Gateway → Orquestador | Rutas REST de los jugadores | **D1:** `least_conn` entre réplicas |
| Gateway → Front | SPA y assets | **D1:** `least_conn` entre réplicas |
| Gateway → Motor | WebSocket (posiciones, mercados) | — |
| Gateway → Usuarios | `auth_request` y login | — |
| Gateway → Admin | `/api/admin/` | S2 |
| Orquestador → Usuarios / Pagos / Motor | Cuentas; billetera; apuestas | **C4:** breaker por destino |
| Motor → Pagos | Mercados, débitos y liquidación | **C4:** breaker |
| Admin → Usuarios / Broker | Login; consultas y órdenes | — |
| Broker ↔ Pagos-consumer / Ingestor | Consultas; órdenes de simulación | — |
| Servicios → sus bases | Datos (una base por dueño) | **C1:** las 3 réplicas de Pagos y el consumidor comparten PG Pagos |
| Ingestor → OpenF1 | Datos de carrera | **I1 / corrección:** es **REST/HTTPS**, no WebSocket (ver abajo) |
| Sidecar de Linkerd en cada conector entre servicios | Reparto por petición, métricas y mTLS | **D2** |

## Qué cambia frente a la C&C del P3

1. **Corrección heredada del P3.** La C&C del `p3_2e` dibuja el conector **Ingestor → OpenF1 como
   WebSocket**, pero el código hace peticiones **REST/HTTPS** (`GET https://api.openf1.org/v1`,
   `services/ingestor/openf1.go`). En el P4 queda como REST, y se formaliza como el Adapter del I1.
2. **Gateway como Load Balancer (D1):** nuevo rol y conectores `least_conn` hacia Orquestador y Front.
3. **Pagos en Hot Spare (C1):** 3 réplicas activas; PG Pagos sigue siendo instancia única.
4. **Service Discovery (C2):** todos los conectores internos se resuelven por nombre de Service
   (CoreDNS) y los pods entran y salen solos de los EndpointSlices. En el P3 cada conector apuntaba a un
   contenedor con nombre fijo.
5. **Circuit Breaker (C4):** breaker en Orquestador → {Usuarios, Pagos, Motor} y en Motor → Pagos.
6. **Service Mesh (D2):** sidecar de Linkerd en cada conector entre servicios de aplicación, con mTLS y
   métricas por salto, más el plano de control. El Gateway queda **sin** sidecar (su reparto sigue
   siendo de Nginx); las bases y RabbitMQ quedan fuera de la malla.
7. **Entrada por `gateway-interno:8080`** para el SSR del Front (antes `gateway:8080`).

## Puntos de control

- **Borrador (mié 9):** puntos 1, 2, 3, 4 y 7 (ya decididos). Es lo que recoge este documento.
- **Tras cada merge de la tanda 2 (vie 11):** confirmar C4 con William, D2 con Daniel e I1 con Iván, y
  ajustar los conectores con lo que entregue cada `despues/README.md`.
- **Final (sáb 12):** revisar contra el sistema que quede en `main`.
