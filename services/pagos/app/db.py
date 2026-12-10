"""Conexion a PostgreSQL con SQLAlchemy."""
import logging
import time
from collections.abc import Iterator

from sqlalchemy import create_engine, text
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import DeclarativeBase, Session, sessionmaker

from app.core.config import settings

logger = logging.getLogger(__name__)

engine = create_engine(
    settings.database_url,
    pool_pre_ping=True,  # descarta conexiones muertas antes de usarlas
    hide_parameters=True,
    pool_size=10,
    max_overflow=20,  # varios usuarios a la vez en la demo
)
SessionLocal = sessionmaker(bind=engine, autoflush=False, autocommit=False, expire_on_commit=False)


class Base(DeclarativeBase):
    """Base declarativa para los modelos ORM."""


def get_db() -> Iterator[Session]:
    """Dependencia de FastAPI que entrega una sesion de BD por request."""
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()


def ping_db() -> bool:
    """True si PostgreSQL responde a un SELECT 1."""
    try:
        with engine.connect() as conn:
            conn.execute(text("SELECT 1"))
        return True
    except OperationalError:
        return False


def wait_for_db(retries: int | None = None, delay: float | None = None) -> None:
    """Espera a que PostgreSQL acepte conexiones (util fuera de docker compose)."""
    retries = settings.db_connect_retries if retries is None else retries
    delay = settings.db_connect_retry_seconds if delay is None else delay
    for attempt in range(1, retries + 1):
        if ping_db():
            return
        logger.warning("PostgreSQL no responde (intento %d/%d), reintentando...", attempt, retries)
        time.sleep(delay)
    raise RuntimeError("No fue posible conectarse a PostgreSQL")


# Clave arbitraria pero fija del advisory lock de init_db. Cualquier numero sirve
# mientras sea el mismo en todas las replicas; este sale de "polebet-init".
_INIT_LOCK_KEY = 0x504F4C45  # 'POLE'


def init_db() -> None:
    """Crea las tablas que falten, serializando las replicas con un advisory lock.

    create_all no modifica tablas existentes: si cambia un modelo hay que
    recrear el volumen (docker compose down -v) o, mas adelante, migrar.

    C1 (Hot Spare): con 3 replicas de Pagos arrancando a la vez contra una base
    vacia, dos create_all simultaneos pueden chocar ("duplicate key" o "relation
    already exists"). pg_advisory_xact_lock hace que solo una replica cree las
    tablas a la vez; las demas esperan y encuentran las tablas ya creadas. El
    lock es a nivel de transaccion: se libera solo al hacer commit. Sin efecto
    en Compose ni en el k3s de un nodo (una sola replica no compite).
    """
    from app import models  # noqa: F401  (registra los modelos en Base.metadata)

    with engine.begin() as conn:
        conn.execute(text("SELECT pg_advisory_xact_lock(:clave)"), {"clave": _INIT_LOCK_KEY})
        Base.metadata.create_all(bind=conn)
