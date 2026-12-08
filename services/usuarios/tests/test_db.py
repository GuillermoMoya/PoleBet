"""init_db: una base creada antes de una columna nueva se completa al arrancar."""
from sqlalchemy import inspect, text

from app.db import COLUMNAS_AGREGADAS, engine, init_db
from tests.conftest import requires_db


def _columnas(tabla: str) -> set[str]:
    return {c["name"] for c in inspect(engine).get_columns(tabla)}


@requires_db
def test_init_db_agrega_las_columnas_que_faltan_en_una_base_vieja(client):
    # Base "anterior al bloqueo del login": sin las columnas nuevas.
    with engine.begin() as conn:
        for tabla, columna, _ in COLUMNAS_AGREGADAS:
            conn.execute(text(f"ALTER TABLE {tabla} DROP COLUMN IF EXISTS {columna}"))
    assert "failed_login_attempts" not in _columnas("users")

    init_db()
    init_db()  # idempotente: la segunda vez no falla

    columnas = _columnas("users")
    for tabla, columna, _ in COLUMNAS_AGREGADAS:
        assert columna in _columnas(tabla)
    assert {"failed_login_attempts", "locked_until"} <= columnas
