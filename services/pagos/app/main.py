"""Servicio Pagos - Prototipo 2 (ArquiSoft).

Punto de entrada de FastAPI. Aqui solo se arma la aplicacion: conexion a
PostgreSQL Pagos y registro de routers. Pagos no recibe trafico del navegador:
lo llaman el Orquestador y el Motor por las rutas /internal/* (ver
app/routers/__init__.py).

Estructura:
    app/
    ├── main.py              # crea la app (este archivo)
    ├── core/config.py       # variables de entorno
    ├── core/internal_auth.py # tokens de servicio (Orquestador y Motor)
    ├── db.py                # engine, sesiones, espera e inicializacion de la BD
    ├── deps.py              # dependencias: DbSession, ServicioInterno
    ├── models.py            # tablas (ver documentation/modelo-datos-p2.pdf)
    ├── schemas/             # modelos Pydantic de entrada/salida
    ├── routers/             # endpoints REST, uno por tema
    └── services/            # logica de negocio
"""
import logging
from contextlib import asynccontextmanager

from fastapi import FastAPI

from app.core.config import settings
from app.db import init_db, wait_for_db
from app.routers import ROUTERS
from app.schemas.common import MessageOut

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
logger = logging.getLogger("pagos")


@asynccontextmanager
async def lifespan(app: FastAPI):
    # Escenario 4: sin los tokens de quienes lo llaman, Pagos no arranca.
    settings.tokens_servicio_configurados()
    # Al arrancar: esperar a PostgreSQL y crear las tablas que falten.
    wait_for_db()
    init_db()
    logger.info("Pagos listo.")
    yield


def create_app() -> FastAPI:
    # Sin /docs, /redoc ni /openapi.json, como Admin (escenario 2 del P3): Pagos
    # no tiene clientes que necesiten el mapa de su API, y en Kubernetes no hay
    # redes de Docker que lo oculten, solo la NetworkPolicy.
    app = FastAPI(
        title=settings.app_name,
        version=settings.app_version,
        lifespan=lifespan,
        docs_url=None,
        redoc_url=None,
        openapi_url=None,
    )

    for router in ROUTERS:
        app.include_router(router)

    @app.get("/", response_model=MessageOut, tags=["health"])
    def root() -> MessageOut:
        return MessageOut(service="pagos", message="Pagos - Prototipo 2")

    return app


app = create_app()
