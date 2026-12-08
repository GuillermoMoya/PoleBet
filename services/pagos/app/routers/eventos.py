"""HU2-06 (parte Pagos): rutas internas de eventos e inscripcion al torneo.

Solo para servicios (header X-Internal-Service-Token):
  POST /internal/events                                 crea el evento al arrancar la simulacion (HU2-07)
  GET  /internal/events/{event_id}                      estados, botin e inscritos
  POST /internal/events/{event_id}/registrations        Orquestador: inscribe y cobra el buy_in (Idempotency-Key)
  GET  /internal/events/{event_id}/registrations/{uid}  Orquestador: ¿esta inscrito? (404 = no)
  POST /internal/events/{event_id}/start                Motor: largada; cierra inscripciones y devuelve si faltan jugadores
  GET  /internal/events/{event_id}/pendientes           Motor: ¿queda algo sin liquidar antes de cerrar el torneo? (HU2-12)

El rol (player/admin) lo valida el Orquestador con la identidad firmada
(X-User-Token); Pagos no.
El token de servicio lo exige la dependencia ServicioInterno del router.
"""
import uuid
from decimal import Decimal
from typing import Annotated, Literal

from fastapi import APIRouter, Header, HTTPException, Query, Response, status
from sqlalchemy import func, select

from app.core.config import settings
from app.deps import DbSession, ServicioInterno
from app.models import BET_PENDING, BET_TORNEO, MARKET_LIQUIDADO, TORNEO_CANCELADO, Bet, Event, EventEntry, Market
from app.routers.markets import _salida as _mercado_out
from app.schemas.eventos import (
    EventCreateIn,
    EventOut,
    EventPendientesOut,
    EventStartOut,
    RegistrationIn,
    RegistrationOut,
)
from app.schemas.markets import MarketOut
from app.services.eventos import (
    DatosEvento,
    EventoConflicto,
    EventoNoExiste,
    InscripcionCerrada,
    SaldoInsuficiente,
    clave_inscripcion,
    crear_evento,
    iniciar_evento,
    inscribir,
    listar_eventos,
    listar_mercados_evento,
    obtener_evento,
    obtener_inscripcion,
)

router = APIRouter(prefix="/internal/events", tags=["eventos"], dependencies=[ServicioInterno])

NO_EXISTE = "El evento no existe"


def _evento_out(evento: Event, inscritos: int) -> EventOut:
    return EventOut(
        event_id=evento.id,
        race_key=evento.race_key,
        status=evento.status,
        tournament_status=evento.tournament_status,
        buy_in=evento.buy_in,
        initial_chips=evento.initial_chips,
        commission_pct=float(evento.commission_pct),
        pot=evento.pot,
        registered=inscritos,
        starts_at=evento.starts_at,
        ended_at=evento.ended_at,
    )


def _inscripcion_out(evento: Event, i: EventEntry, saldo: int | None = None, nueva: bool = False) -> RegistrationOut:
    return RegistrationOut(
        event_id=evento.id,
        user_id=i.user_id,
        tournament_status=evento.tournament_status,
        refunded=evento.tournament_status == TORNEO_CANCELADO,
        buy_in=evento.buy_in,
        initial_chips=evento.initial_chips,
        pot=evento.pot,
        saldo=saldo,
        nueva=nueva,
    )


@router.post(
    "",
    response_model=EventOut,
    status_code=status.HTTP_201_CREATED,
    responses={200: {"description": "El evento ya existía con la misma configuración"}, 409: {"description": "Id ya usado con otra configuración"}},
)
def crear(datos: EventCreateIn, db: DbSession, response: Response) -> EventOut:
    try:
        r = crear_evento(
            db,
            DatosEvento(
                event_id=datos.event_id,
                race_key=datos.race_key.strip(),
                starts_at=datos.starts_at,
                buy_in=datos.buy_in if datos.buy_in is not None else settings.event_buy_in,
                initial_chips=datos.initial_chips if datos.initial_chips is not None else settings.event_initial_chips,
                commission_pct=datos.commission_pct if datos.commission_pct is not None else Decimal(settings.event_commission_pct),
            ),
        )
    except EventoConflicto:
        raise HTTPException(status.HTTP_409_CONFLICT, "Ese id de evento ya existe con otra configuración") from None
    if not r.nuevo:
        response.status_code = status.HTTP_200_OK
    return _evento_out(r.evento, r.inscritos)


@router.get("", response_model=list[EventOut])
def listar(
    db: DbSession,
    response: Response,
    estados: Annotated[str, Query(alias="status")] = "programado,en_curso",
) -> list[EventOut]:
    """Calendario (HU2-05): eventos cuyo status esta en la lista separada por
    comas (por defecto programado,en_curso). Cada uno con su nº de inscritos."""
    pedidos = [s.strip() for s in estados.split(",") if s.strip()]
    response.headers["Cache-Control"] = "no-store"  # inscritos y botin cambian en vivo
    return [_evento_out(r.evento, r.inscritos) for r in listar_eventos(db, pedidos)]


@router.get("/{event_id}", response_model=EventOut, responses={404: {"description": NO_EXISTE}})
def consultar(event_id: uuid.UUID, db: DbSession) -> EventOut:
    try:
        r = obtener_evento(db, event_id)
    except EventoNoExiste:
        raise HTTPException(status.HTTP_404_NOT_FOUND, NO_EXISTE) from None
    return _evento_out(r.evento, r.inscritos)


@router.get(
    "/{event_id}/markets",
    response_model=list[MarketOut],
    responses={404: {"description": NO_EXISTE}},
)
def mercados_del_evento(
    event_id: uuid.UUID,
    db: DbSession,
    response: Response,
    kind: Annotated[Literal["estatica", "dinamica"] | None, Query()] = None,
) -> list[MarketOut]:
    """Mercados de un evento (HU2-05). Con kind=estatica, solo las estaticas."""
    try:
        mercados = listar_mercados_evento(db, event_id, kind)
    except EventoNoExiste:
        raise HTTPException(status.HTTP_404_NOT_FOUND, NO_EXISTE) from None
    response.headers["Cache-Control"] = "no-store"
    return [_mercado_out(m) for m in mercados]


@router.post(
    "/{event_id}/registrations",
    response_model=RegistrationOut,
    status_code=status.HTTP_201_CREATED,
    responses={
        200: {"description": "Ya estaba inscrito: no se cobra de nuevo"},
        400: {"description": "Idempotency-Key inválida"},
        404: {"description": "Evento inexistente"},
        409: {"description": "La carrera ya largó: inscripciones cerradas"},
        422: {"description": "Saldo insuficiente"},
    },
)
def inscribirse(
    event_id: uuid.UUID,
    datos: RegistrationIn,
    db: DbSession,
    response: Response,
    idempotency_key: Annotated[str | None, Header(alias="Idempotency-Key")] = None,
) -> RegistrationOut:
    if idempotency_key != clave_inscripcion(event_id, datos.user_id):
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "Idempotency-Key inválida")
    try:
        r = inscribir(db, event_id, datos.user_id)
    except EventoNoExiste:
        raise HTTPException(status.HTTP_404_NOT_FOUND, NO_EXISTE) from None
    except InscripcionCerrada:
        raise HTTPException(status.HTTP_409_CONFLICT, "La carrera ya empezó: las inscripciones están cerradas") from None
    except SaldoInsuficiente:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_ENTITY, "Saldo insuficiente para la inscripción") from None
    if not r.nueva:
        response.status_code = status.HTTP_200_OK
    return _inscripcion_out(r.evento, r.inscripcion, r.saldo, r.nueva)


@router.get(
    "/{event_id}/registrations/{user_id}",
    response_model=RegistrationOut,
    responses={404: {"description": "Evento inexistente o jugador no inscrito"}},
)
def consultar_inscripcion(event_id: uuid.UUID, user_id: uuid.UUID, db: DbSession) -> RegistrationOut:
    try:
        evento, i = obtener_inscripcion(db, event_id, user_id)
    except EventoNoExiste:
        raise HTTPException(status.HTTP_404_NOT_FOUND, NO_EXISTE) from None
    if i is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "El jugador no está inscrito")
    return _inscripcion_out(evento, i)


@router.get("/{event_id}/pendientes", response_model=EventPendientesOut, responses={404: {"description": NO_EXISTE}})
def pendientes(event_id: uuid.UUID, db: DbSession, response: Response) -> EventPendientesOut:
    """Cuenta lo que impide cerrar el torneo: mercados no liquidados y apuestas de torneo pending."""
    if db.get(Event, event_id) is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, NO_EXISTE)
    mercados = db.scalar(
        select(func.count()).select_from(Market).where(Market.event_id == event_id, Market.status != MARKET_LIQUIDADO)
    )
    apuestas = db.scalar(
        select(func.count())
        .select_from(Bet)
        .where(Bet.event_id == event_id, Bet.mode == BET_TORNEO, Bet.status == BET_PENDING)
    )
    response.headers["Cache-Control"] = "no-store"
    return EventPendientesOut(event_id=event_id, mercados_sin_liquidar=mercados, apuestas_torneo_pending=apuestas)


@router.post("/{event_id}/start", response_model=EventStartOut, responses={404: {"description": NO_EXISTE}})
def largar(event_id: uuid.UUID, db: DbSession) -> EventStartOut:
    try:
        r = iniciar_evento(db, event_id)
    except EventoNoExiste:
        raise HTTPException(status.HTTP_404_NOT_FOUND, NO_EXISTE) from None
    return EventStartOut(
        event_id=r.evento.id,
        status=r.evento.status,
        tournament_status=r.evento.tournament_status,
        pot=r.evento.pot,
        initial_chips=r.evento.initial_chips,
        players=r.jugadores,
        refunded=r.devueltas,
        nueva=r.nueva,
    )
