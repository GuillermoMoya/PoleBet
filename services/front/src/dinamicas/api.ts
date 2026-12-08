// REST de HU2-08 contra el Orquestador (por el API Gateway, /api).

import { ErrorHttp, http } from "../api/http";
import type { DetalleEvento, MensajeDinamico, MiApuesta, PeticionApuesta, RespuestaApuesta } from "../api/tipos";
import { esMensajeDinamico } from "./dinamico";

// GET /api/dinamica-actual: la foto inicial del mercado dinamico vigente, que
// el Orquestador lee del Motor. El front la pide al cargar /carrera para
// mostrar la apuesta en vivo sin esperar al reenvio del WebSocket (~5 s).
// Devuelve null si no hay ninguno (404) o si la respuesta no tiene la forma.
export async function obtenerDinamicaActual(signal?: AbortSignal): Promise<MensajeDinamico | null> {
  try {
    const m = await http.get<unknown>("api", "/dinamica-actual", { signal });
    return esMensajeDinamico(m) ? m : null;
  } catch (error) {
    if (error instanceof ErrorHttp && error.status === 404) return null;
    throw error;
  }
}

// GET /api/eventos/{evento_id} (§3.4, HU2-05; la sirve el Orquestador,
// internal/eventos). Si falla (red, evento inexistente) o no trae la forma
// esperada, devuelve null y el panel dice "el modo se confirma al apostar":
// el modo es solo informativo, el motor lo decide al apostar.
export async function obtenerEvento(eventoId: string, signal?: AbortSignal): Promise<DetalleEvento | null> {
  try {
    const d = await http.get<DetalleEvento>("api", `/eventos/${encodeURIComponent(eventoId)}`, { signal });
    return d && d.evento && d.mi_inscripcion ? d : null;
  } catch (causa) {
    if (causa instanceof DOMException && causa.name === "AbortError") throw causa;
    return null;
  }
}

// POST /api/apuestas (§3.6) con la Idempotency-Key del intento. 201 nueva,
// 200 reenvio con la misma clave (no se debita de nuevo). Lanza ErrorHttp con
// el codigo del contrato si falla.
export function apostar(peticion: PeticionApuesta, clave: string): Promise<RespuestaApuesta> {
  return http.post<RespuestaApuesta>("api", "/apuestas", peticion, { headers: { "Idempotency-Key": clave } });
}

// GET /api/mercados/{mercado_id}/mi-apuesta (§3.7, HU2-13). null si el
// jugador no aposto (404 sin_apuesta) o el mercado no existe; otros errores
// se lanzan.
export async function obtenerMiApuesta(mercadoId: string, signal?: AbortSignal): Promise<MiApuesta | null> {
  try {
    return await http.get<MiApuesta>("api", `/mercados/${encodeURIComponent(mercadoId)}/mi-apuesta`, { signal });
  } catch (causa) {
    if (causa instanceof ErrorHttp && causa.status === 404) return null;
    throw causa;
  }
}
