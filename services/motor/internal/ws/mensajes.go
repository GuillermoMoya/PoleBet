package ws

// Mensaje es el sobre comun de todo lo que el motor envia por WebSocket.
// El front decide que hacer segun Type; la forma de Payload depende del tipo
// (ver README del motor).
type Mensaje struct {
	Type    string `json:"type"`
	Payload any    `json:"payload"`
}

// Tipos de mensaje acordados. Agregar aqui cualquier tipo nuevo para que el
// front y los demas modulos usen el mismo nombre.
const (
	TipoPosiciones       = "posiciones"        // difusion (HU-05)
	TipoResultadoApuesta = "resultado_apuesta" // a un usuario (HU-08)
	TipoRankingTorneo    = "ranking_torneo"    // difusion (HU2-11)
	TipoMercadoDinamico  = "mercado_dinamico"  // difusion (HU2-08): abre, cierra y resuelve
	TipoPista            = "pista"             // difusion (HU2-15): trazado del circuito para el visor
	TipoCoordenadas      = "coordenadas"       // difusion (HU2-15): x/y de los autos del ultimo tramo
)
