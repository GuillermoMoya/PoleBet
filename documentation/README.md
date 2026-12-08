# Documentación de PoleBet

Índice de `documentation/`. La visión general y cómo levantar el sistema están
en el [`README.md`](../README.md) de la raíz; cada servicio documenta su código
en `services/<nombre>/README.md`.

Numeración: **HU-NN** son historias del Prototipo 1, **HU2-NN** del Prototipo 2
y **T2-NN / T3-NN** tareas técnicas del P2 y del P3.

## Vigente

| Archivo | Contenido |
|---|---|
| [`modelo-datos-p2.pdf`](modelo-datos-p2.pdf) / `.png` | Modelo de datos del sistema actual (fuente HTML en `fuentes/`) |
| [`orquestador-api.md`](orquestador-api.md) | Contrato del API del Orquestador (T2-02) |

### Historias del Prototipo 2

| Archivo | Historia |
|---|---|
| [`hu2-06-inscripcion-evento.md`](hu2-06-inscripcion-evento.md) | Inscripción al torneo (parte Pagos) |
| [`hu2-07-evento-mercados-estaticos.md`](hu2-07-evento-mercados-estaticos.md) | Evento programado y apuestas estáticas |
| [`hu2-08-apuestas-dinamicas.md`](hu2-08-apuestas-dinamicas.md) | Apuestas dinámicas |
| [`hu2-10-liquidacion-individual.md`](hu2-10-liquidacion-individual.md) | Liquidación individual |
| [`hu2-11-fichas-ranking.md`](hu2-11-fichas-ranking.md) | Fichas y ranking del torneo |
| [`hu2-12-reparto-botin.md`](hu2-12-reparto-botin.md) | Reparto del botín |
| [`hu2-14-posiciones-en-vivo.md`](hu2-14-posiciones-en-vivo.md) | Posiciones en vivo |
| [`hu2-20-resumen-financiero.md`](hu2-20-resumen-financiero.md) | Resumen financiero (consulta del admin) |
| [`hu2-21-rentabilidad.md`](hu2-21-rentabilidad.md) | Rentabilidad por tipo y plantilla (consulta del admin) |
| [`hu2-22-horarios-participacion.md`](hu2-22-horarios-participacion.md) | Horarios y participación por modo (consulta del admin) |

Las historias sin ficha propia (HU2-01 a 05, 09, 13, 15 a 19, 23) están
documentadas en el README del servicio que las implementa.

### Prototipo 3: escenarios de seguridad

| Carpeta | Escenario |
|---|---|
| [`prototipo3/escenario-2-reverse-proxy/`](prototipo3/escenario-2-reverse-proxy/README.md) | Reverse proxy: Admin detrás del Gateway (T3-03) |
| [`prototipo3/escenario-3-segmentacion/`](prototipo3/escenario-3-segmentacion/README.md) | Segmentación de red (T3-02) |
| [`prototipo3/escenario-4-auth-servicios/`](prototipo3/escenario-4-auth-servicios/README.md) | Autenticación entre servicios (T3-05) |

Cada carpeta tiene la evidencia `antes/` y `despues/`. El escenario 1 (canal
seguro, HTTPS) está documentado en
[`../services/gateway/README.md`](../services/gateway/README.md) y el 5 (rate
limiting) en los README del Gateway y de Usuarios, con los resultados de carga
en [`../resultados/`](../resultados/).

## Histórico

- [`limpieza-prototipo-1.md`](limpieza-prototipo-1.md): inventario de lo que
  quedaba del P1, los problemas de código encontrados al sincronizar la
  documentación y cómo se resolvió cada uno.

- [`p1/`](p1/README.md): documentación del Prototipo 1. No describe el sistema
  actual.
