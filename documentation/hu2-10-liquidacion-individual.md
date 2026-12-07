# HU2-10 · Liquidación individual

**Responsable:** Michael Caicedo · **Servicios:** Motor (worker) y Pagos (dinero)

## Qué hace
Cuando un mercado del P2 ya tiene resultado, el Motor paga en tokens las apuestas
**individuales**: si la opción del jugador es la ganadora recibe `monto × multiplicador`
(truncado); si no, nada (ya se le había debitado al apostar, HU2-09). Al jugador le llega
`resultado_apuesta` por WebSocket. El mismo worker liquida después las apuestas de **torneo**
en fichas con el almacén de HU2-11 (ver [`hu2-11-fichas-ranking.md`](hu2-11-fichas-ranking.md)).

## Flujo
```
Pagos: markets.status = cerrado  +  markets.winning_option = "<opción>"
            │   (POST /internal/markets/{id}/resolve: HU2-07 estáticas, HU2-08 dinámicas)
            ▼
Motor, worker cada 5 s (internal/liquidar)
  1. GET  /internal/markets?status=cerrado&resuelto=true
  2. GET  /internal/markets/{id}/bets?mode=individual&status=pending
  3. POST /internal/settlements  {bet_id, result: won|lost}   Idempotency-Key: bet-settlement:{bet_id}
  4. WebSocket "resultado_apuesta" al dueño de la apuesta
  5. GET  /internal/markets/{id}/bets?mode=torneo&status=pending   (solo con Redis, HU2-11)
     fichas en Redis + POST /internal/bets/torneo/{id}/settlement + "resultado_apuesta"
     y, al final del mercado, "ranking_torneo"
  6. POST /internal/markets/{id}/liquidated   (cerrado → liquidado, solo sin pendientes de ningún modo)
```

## Contrato con quien resuelve los mercados
Para que un mercado se liquide basta con dejarlo en `status = 'cerrado'` y escribir
`winning_option` con el texto exacto de una de sus opciones. HU2-10 hace el resto.
En el sistema lo hacen los Gestores del Motor con `POST /internal/markets/{id}/resolve`
de Pagos: HU2-07 (`internal/estaticas`) al terminar la carrera y HU2-08
(`internal/dinamicas`) al terminar la observación.

## Garantías
- **No paga dos veces (RNF-12):** la clave de cada pago es `bet-settlement:{bet_id}`;
  una apuesta pagada deja de estar pendiente.
- **Tolerante a fallos:** si un pago falla, el mercado no se marca liquidado y se
  reintenta en la siguiente vuelta; lo ya pagado no se repite.
- El aviso por WebSocket no bloquea: si el jugador no está conectado, el pago igual queda.
- Sin Redis (`REDIS_URL`) las apuestas de torneo quedan pendientes y el mercado no se marca
  liquidado: nunca se paga un torneo en tokens.

## Probar a mano
Con un mercado `cerrado` que tenga apuestas individuales:
```sql
UPDATE markets SET status = 'cerrado', winning_option = 'VER' WHERE id = '<market_id>';
```
En ≤ 5 s las apuestas pasan a `won`/`lost`, el ganador recibe sus tokens y el mercado queda `liquidado`
(si también tiene apuestas de torneo pendientes, queda `cerrado` hasta liquidarlas).

## Historia
- Este worker es el único que liquida. El del P1 (`internal/liquidacion`, mercados
  de Mongo) se retiró (ver [`limpieza-prototipo-1.md`](limpieza-prototipo-1.md)).
