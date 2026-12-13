// Package torneos expone por REST interno el estado en vivo de un jugador en
// el torneo de un evento (HU2-11): sus fichas, su puesto y cuanto ha apostado.
// Lo consulta el Orquestador para la pagina del usuario (HU2-03) mientras el
// torneo esta activo; con el torneo repartido, el resultado final lo da Pagos.
//
// El paquete no importa fichas: main adapta el almacen a Jugadores, igual que
// hace con apostar y liquidar.
package torneos

import (
	"context"
	"crypto/hmac"
	"log"
	"net/http"

	"github.com/arquisoft/motor/internal/circuito"
	"github.com/arquisoft/motor/internal/httpx"
)

// Jugador es la respuesta de la ruta (contrato en documentation/orquestador-api.md).
type Jugador struct {
	Fichas          int64 `json:"fichas"`
	Puesto          int   `json:"puesto"`
	FichasApostadas int64 `json:"fichas_apostadas"`
}

// Jugadores es lo que la ruta necesita del almacen de fichas. ok=false si el
// torneo no esta en Redis o el usuario no esta inscrito.
type Jugadores interface {
	Jugador(ctx context.Context, eventoID, userID string) (Jugador, bool, error)
}

// Register monta GET /internal/torneos/{evento_id}/jugadores/{user_id} (token
// de servicio). token "" = no se monta la ruta. Con fuente nil (motor sin
// Redis) la ruta existe pero responde 503: el Orquestador trata cualquier
// respuesta distinta de 200 como aviso, y asi queda claro en el log por que.
//
//	200 → Jugador
//	401 → {"error": "servicio no autorizado"}
//	404 → {"error": ..., "codigo": "jugador_no_inscrito"}
//	503 → {"error": ...} sin Redis o si Redis falla
func Register(mux *http.ServeMux, fuente Jugadores, token string) {
	if token == "" {
		return
	}
	mux.HandleFunc("GET /internal/torneos/{evento_id}/jugadores/{user_id}", func(w http.ResponseWriter, r *http.Request) {
		if !hmac.Equal([]byte(r.Header.Get("X-Internal-Service-Token")), []byte(token)) {
			httpx.EscribirJSON(w, http.StatusUnauthorized, map[string]string{"error": "servicio no autorizado"})
			return
		}
		if fuente == nil {
			// C4: el 503 es de Redis, no del Motor (ver circuito.HeaderDependencia).
			w.Header().Set(circuito.HeaderDependencia, "redis")
			httpx.EscribirJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "el torneo en fichas no esta habilitado (sin Redis)"})
			return
		}
		eventoID, userID := r.PathValue("evento_id"), r.PathValue("user_id")
		j, ok, err := fuente.Jugador(r.Context(), eventoID, userID)
		if err != nil {
			log.Printf("torneos: leer jugador %s del evento %s: %v", userID, eventoID, err)
			w.Header().Set(circuito.HeaderDependencia, "redis")
			httpx.EscribirJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "no se pudieron leer las fichas del torneo"})
			return
		}
		if !ok {
			httpx.EscribirJSON(w, http.StatusNotFound, map[string]string{
				"error":  "el jugador no esta inscrito en un torneo activo de este evento",
				"codigo": "jugador_no_inscrito",
			})
			return
		}
		httpx.EscribirJSON(w, http.StatusOK, j)
	})
}
