package main

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestPedirAtrapaErrorPorRegistro(t *testing.T) {
	// Simulamos un servidor de OpenF1 que devuelve un arreglo con 1 JSON válido, 1 string suelto, y 1 JSON válido.
	mockServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		// El string "esto_es_basura" rompería el Unmarshal antiguo.
		w.Write([]byte(`[{"driver_number": 1}, "esto_es_basura", {"driver_number": 2}]`))
	}))
	defer mockServer.Close()

	cli := &clienteOpenF1{
		base: mockServer.URL,
		http: mockServer.Client(),
	}

	filas, err := cli.pedir(context.Background(), mockServer.URL)

	// El Adapter (después) debe ser capaz de rescatar los 2 válidos e ignorar la basura sin devolver error fatal.
	if err != nil {
		t.Fatalf("Se esperaba que el error fuera atrapado por registro, pero falló todo: %v", err)
	}

	if len(filas) != 2 {
		t.Errorf("Se esperaban 2 registros válidos, se obtuvieron %d", len(filas))
	}
}
