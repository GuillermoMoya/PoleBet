package torneos

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/arquisoft/motor/internal/circuito"
)

const tokenPrueba = "token-del-orquestador-de-32-caracteres!"

type fuenteFalsa struct {
	jugadores map[string]Jugador // evento/usuario -> jugador
	err       error
}

func (f fuenteFalsa) Jugador(_ context.Context, eventoID, userID string) (Jugador, bool, error) {
	if f.err != nil {
		return Jugador{}, false, f.err
	}
	j, ok := f.jugadores[eventoID+"/"+userID]
	return j, ok, nil
}

func pedir(t *testing.T, fuente Jugadores, token, ruta string) (*httptest.ResponseRecorder, map[string]any) {
	t.Helper()
	mux := http.NewServeMux()
	Register(mux, fuente, tokenPrueba)
	req := httptest.NewRequest(http.MethodGet, ruta, nil)
	if token != "" {
		req.Header.Set("X-Internal-Service-Token", token)
	}
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)
	var cuerpo map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &cuerpo); err != nil {
		t.Fatalf("respuesta no es JSON (%d): %q", rec.Code, rec.Body.String())
	}
	if ct := rec.Header().Get("Content-Type"); ct != "application/json" {
		t.Errorf("Content-Type = %q", ct)
	}
	return rec, cuerpo
}

func TestJugadorInscrito(t *testing.T) {
	f := fuenteFalsa{jugadores: map[string]Jugador{"e1/u1": {Fichas: 1130, Puesto: 2, FichasApostadas: 600}}}
	rec, cuerpo := pedir(t, f, tokenPrueba, "/internal/torneos/e1/jugadores/u1")
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d: %v", rec.Code, cuerpo)
	}
	if cuerpo["fichas"] != 1130.0 || cuerpo["puesto"] != 2.0 || cuerpo["fichas_apostadas"] != 600.0 {
		t.Fatalf("cuerpo = %v", cuerpo)
	}
}

func TestJugadorNoInscritoDa404ConCodigo(t *testing.T) {
	f := fuenteFalsa{jugadores: map[string]Jugador{"e1/u1": {Fichas: 1000, Puesto: 1}}}
	for _, ruta := range []string{"/internal/torneos/e1/jugadores/u2", "/internal/torneos/otro/jugadores/u1"} {
		rec, cuerpo := pedir(t, f, tokenPrueba, ruta)
		if rec.Code != http.StatusNotFound || cuerpo["codigo"] != "jugador_no_inscrito" {
			t.Errorf("%s: status %d, cuerpo %v", ruta, rec.Code, cuerpo)
		}
	}
}

func TestSinTokenOTokenIncorrectoDa401(t *testing.T) {
	f := fuenteFalsa{jugadores: map[string]Jugador{"e1/u1": {Fichas: 1000, Puesto: 1}}}
	for _, token := range []string{"", "otro-token"} {
		rec, cuerpo := pedir(t, f, token, "/internal/torneos/e1/jugadores/u1")
		if rec.Code != http.StatusUnauthorized || cuerpo["error"] != "servicio no autorizado" {
			t.Errorf("token %q: status %d, cuerpo %v", token, rec.Code, cuerpo)
		}
	}
}

func TestRedisFallaDa503(t *testing.T) {
	rec, cuerpo := pedir(t, fuenteFalsa{err: errors.New("redis caido")}, tokenPrueba, "/internal/torneos/e1/jugadores/u1")
	if rec.Code != http.StatusServiceUnavailable || cuerpo["error"] == nil {
		t.Fatalf("status %d, cuerpo %v", rec.Code, cuerpo)
	}
	// C4: el 503 es de Redis; el circuito del Orquestador no lo cuenta.
	if got := rec.Header().Get(circuito.HeaderDependencia); got != "redis" {
		t.Errorf("%s = %q, se esperaba redis", circuito.HeaderDependencia, got)
	}
}

func TestSinRedisDa503(t *testing.T) {
	rec, cuerpo := pedir(t, nil, tokenPrueba, "/internal/torneos/e1/jugadores/u1")
	if rec.Code != http.StatusServiceUnavailable || cuerpo["error"] == nil {
		t.Fatalf("status %d, cuerpo %v", rec.Code, cuerpo)
	}
	if got := rec.Header().Get(circuito.HeaderDependencia); got != "redis" {
		t.Errorf("%s = %q, se esperaba redis", circuito.HeaderDependencia, got)
	}
}

func TestSinTokenConfiguradoNoSeMonta(t *testing.T) {
	mux := http.NewServeMux()
	Register(mux, fuenteFalsa{}, "")
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/internal/torneos/e1/jugadores/u1", nil))
	if rec.Code != http.StatusNotFound {
		t.Fatalf("status = %d", rec.Code)
	}
}
