"""D1 (Michael): crea un evento y un mercado estatico ABIERTO en Pagos, para
que scripts/carga_d1.js tenga donde apostar en la base local.

No se corre en el host: Pagos no publica su puerto al host (solo esta en la
red interna de Docker). Se corre DENTRO del contenedor de Pagos, que si puede
hablar con http://127.0.0.1:8000 (el mismo Pagos).

Uso (desde la raiz del repo, en Git Bash, con el stack arriba):
  docker compose cp scripts/seed_evento_prueba.py pagos:/tmp/seed.py
  docker compose exec pagos python3 /tmp/seed.py

Usa el mismo token de servicio que ya tiene el Orquestador configurado
(TOKEN_ORQUESTADOR_PAGOS en tu .env), asi que no hace falta tocar nada mas.
"""
import datetime
import json
import os
import urllib.error
import urllib.request
import uuid

BASE = "http://127.0.0.1:8000"
# Mismo valor que TOKEN_ORQUESTADOR_PAGOS en tu .env (Pagos acepta ese o el de Motor).
TOKEN = os.environ.get("TOKEN_DESDE_ORQUESTADOR", "dev-token-orquestador-a-pagos-cambiar-xxx")


def llamar(metodo, ruta, cuerpo=None):
    datos = json.dumps(cuerpo).encode("utf-8") if cuerpo is not None else None
    peticion = urllib.request.Request(
        BASE + ruta,
        data=datos,
        method=metodo,
        headers={"Content-Type": "application/json", "X-Internal-Service-Token": TOKEN},
    )
    try:
        with urllib.request.urlopen(peticion) as resp:
            return resp.status, resp.read().decode("utf-8")
    except urllib.error.HTTPError as err:
        return err.code, err.read().decode("utf-8")


def main():
    evento_id = str(uuid.uuid4())
    mercado_id = str(uuid.uuid4())
    largada = (datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(hours=1)).isoformat()

    estado, cuerpo = llamar(
        "POST",
        "/internal/events",
        {
            "event_id": evento_id,
            "race_key": "d1-carga-prueba",
            "starts_at": largada,
            "buy_in": 100,
            "initial_chips": 1000,
            "commission_pct": 5,
        },
    )
    print(f"POST /internal/events -> {estado}: {cuerpo}")
    if estado not in (200, 201):
        raise SystemExit("No se pudo crear el evento; revisa el token o el mensaje de arriba.")

    estado, cuerpo = llamar(
        "POST",
        "/internal/markets",
        {
            "market_id": mercado_id,
            "event_id": evento_id,
            "kind": "estatica",
            "template": "ganador",
            "question": "D1 (carga de prueba): gana la opcion si?",
            "options": [
                {"opcion": "si", "multiplicador": 2.0},
                {"opcion": "no", "multiplicador": 1.5},
            ],
            "status": "abierto",
        },
    )
    print(f"POST /internal/markets -> {estado}: {cuerpo}")
    if estado not in (200, 201):
        raise SystemExit("No se pudo crear el mercado; revisa el mensaje de arriba.")

    print()
    print("Listo. Evento y mercado de prueba creados:")
    print(f"  evento_id  = {evento_id}")
    print(f"  mercado_id = {mercado_id}")
    print("Ya puedes correr scripts/carga_d1.js: deberia encontrar este mercado y apostar.")


if __name__ == "__main__":
    main()
