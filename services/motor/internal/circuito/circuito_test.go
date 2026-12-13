package circuito

import (
	"bytes"
	"context"
	"errors"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// destino es un servidor de prueba cuyo estado de respuesta se cambia en
// caliente; cuenta las llamadas que le llegan.
type destino struct {
	srv      *httptest.Server
	estado   atomic.Int32
	llamadas atomic.Int32
}

// nuevoDestino arranca el servidor respondiendo con estado.
func nuevoDestino(t *testing.T, estado int) *destino {
	t.Helper()
	d := &destino{}
	d.estado.Store(int32(estado))
	d.srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		d.llamadas.Add(1)
		w.WriteHeader(int(d.estado.Load()))
		_, _ = w.Write([]byte(`{"detalle":"x"}`))
	}))
	t.Cleanup(d.srv.Close)
	return d
}

// cliente arma un http.Client que pasa por el circuito t.
func cliente(t *Transporte) *http.Client {
	return &http.Client{Transport: t, Timeout: time.Second}
}

// ajustesPrueba: 3 fallos para abrir y 50 ms abierto, para que las pruebas
// sean rapidas.
var ajustesPrueba = Ajustes{FallosParaAbrir: 3, TiempoAbierto: 50 * time.Millisecond}

// pedir hace un GET y devuelve el estado (0 si hubo error) y el error.
func pedir(c *http.Client, url string) (int, error) {
	resp, err := c.Get(url)
	if err != nil {
		return 0, err
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, resp.Body)
	return resp.StatusCode, nil
}

func TestValoresPorDefecto(t *testing.T) {
	if FallosParaAbrir != 5 || TiempoAbierto != 30*time.Second {
		t.Errorf("por defecto = %d fallos y %v abierto, se esperaba 5 y 30s", FallosParaAbrir, TiempoAbierto)
	}
	if got := Nuevo("pagos", nil, Ajustes{}).Estado(); got != "cerrado" {
		t.Errorf("estado inicial = %q, se esperaba cerrado", got)
	}
}

// Tras N respuestas 503 seguidas el circuito se abre y la siguiente llamada
// falla al instante con ErrAbierto, sin llegar al destino.
func TestAbreTrasFallosSeguidos(t *testing.T) {
	d := nuevoDestino(t, http.StatusServiceUnavailable)
	tr := Nuevo("pagos", nil, ajustesPrueba)
	c := cliente(tr)

	for i := 0; i < 3; i++ {
		estado, err := pedir(c, d.srv.URL)
		if err != nil || estado != 503 {
			t.Fatalf("llamada %d: estado=%d err=%v, se esperaba el 503 del destino", i+1, estado, err)
		}
	}
	if tr.Estado() != "abierto" {
		t.Fatalf("estado = %s, se esperaba abierto", tr.Estado())
	}

	inicio := time.Now()
	_, err := pedir(c, d.srv.URL)
	if !errors.Is(err, ErrAbierto) {
		t.Fatalf("err = %v, se esperaba ErrAbierto", err)
	}
	if dur := time.Since(inicio); dur > 20*time.Millisecond {
		t.Errorf("con el circuito abierto tardo %v; debe fallar al instante", dur)
	}
	if got := d.llamadas.Load(); got != 3 {
		t.Errorf("llamadas al destino = %d, se esperaban 3 (la cuarta no sale)", got)
	}
}

// Los errores de red (destino apagado) tambien abren el circuito.
func TestErrorDeRedCuentaComoFallo(t *testing.T) {
	d := nuevoDestino(t, http.StatusOK)
	url := d.srv.URL
	d.srv.Close()
	tr := Nuevo("pagos", nil, ajustesPrueba)
	c := cliente(tr)

	for i := 0; i < 3; i++ {
		if _, err := pedir(c, url); err == nil || errors.Is(err, ErrAbierto) {
			t.Fatalf("llamada %d: err = %v, se esperaba error de red", i+1, err)
		}
	}
	if _, err := pedir(c, url); !errors.Is(err, ErrAbierto) {
		t.Fatalf("err = %v, se esperaba ErrAbierto", err)
	}
}

// Un timeout del cliente es un fallo: es el caso de Pagos colgado.
func TestTimeoutCuentaComoFallo(t *testing.T) {
	lento := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		select {
		case <-r.Context().Done():
		case <-time.After(time.Second):
		}
	}))
	t.Cleanup(lento.Close)
	tr := Nuevo("pagos", nil, ajustesPrueba)
	c := &http.Client{Transport: tr, Timeout: 20 * time.Millisecond}

	for i := 0; i < 3; i++ {
		if _, err := pedir(c, lento.URL); err == nil {
			t.Fatalf("llamada %d sin error, se esperaba timeout", i+1)
		}
	}
	if tr.Estado() != "abierto" {
		t.Errorf("estado = %s, se esperaba abierto tras 3 timeouts", tr.Estado())
	}
}

// 4xx y 500 son respuestas del servicio, no caidas: no abren el circuito.
func TestRespuestasQueNoSonCaida(t *testing.T) {
	for _, estado := range []int{400, 401, 404, 409, 422, 500} {
		d := nuevoDestino(t, estado)
		tr := Nuevo("pagos", nil, ajustesPrueba)
		c := cliente(tr)
		for i := 0; i < 5; i++ {
			if got, err := pedir(c, d.srv.URL); err != nil || got != estado {
				t.Fatalf("%d: estado=%d err=%v", estado, got, err)
			}
		}
		if tr.Estado() != "cerrado" {
			t.Errorf("%d: estado = %s, se esperaba cerrado", estado, tr.Estado())
		}
	}
}

// Un exito entre fallos reinicia la cuenta: se necesitan N fallos SEGUIDOS.
func TestExitoReiniciaLaCuenta(t *testing.T) {
	d := nuevoDestino(t, http.StatusServiceUnavailable)
	tr := Nuevo("pagos", nil, ajustesPrueba)
	c := cliente(tr)

	for _, estado := range []int{503, 503, 200, 503, 503} {
		d.estado.Store(int32(estado))
		_, _ = pedir(c, d.srv.URL)
	}
	if tr.Estado() != "cerrado" {
		t.Errorf("estado = %s, se esperaba cerrado (nunca hubo 3 fallos seguidos)", tr.Estado())
	}
}

// Ciclo completo: abierto -> (pasa TiempoAbierto) semiabierto -> la llamada de
// prueba responde -> cerrado. Cada transicion queda en el log.
func TestSeRecuperaSoloYDejaLog(t *testing.T) {
	var salida bytes.Buffer
	log.SetOutput(&salida)
	t.Cleanup(func() { log.SetOutput(os.Stderr) })

	d := nuevoDestino(t, http.StatusServiceUnavailable)
	tr := Nuevo("pagos", nil, ajustesPrueba)
	c := cliente(tr)
	for i := 0; i < 3; i++ {
		_, _ = pedir(c, d.srv.URL)
	}

	// El destino vuelve, pero mientras este abierto nadie lo sabe.
	d.estado.Store(http.StatusOK)
	if _, err := pedir(c, d.srv.URL); !errors.Is(err, ErrAbierto) {
		t.Fatalf("err = %v, se esperaba ErrAbierto antes de TiempoAbierto", err)
	}

	time.Sleep(60 * time.Millisecond)
	if tr.Estado() != "semiabierto" {
		t.Fatalf("estado = %s, se esperaba semiabierto", tr.Estado())
	}
	if got, err := pedir(c, d.srv.URL); err != nil || got != 200 {
		t.Fatalf("llamada de prueba: estado=%d err=%v", got, err)
	}
	if tr.Estado() != "cerrado" {
		t.Fatalf("estado = %s, se esperaba cerrado", tr.Estado())
	}

	for _, linea := range []string{
		"circuito hacia pagos: cerrado -> abierto",
		"circuito hacia pagos: abierto -> semiabierto",
		"circuito hacia pagos: semiabierto -> cerrado",
	} {
		if !strings.Contains(salida.String(), linea) {
			t.Errorf("falta en el log %q; log:\n%s", linea, salida.String())
		}
	}
}

// Si la llamada de prueba de semiabierto falla, el circuito vuelve a abrirse.
func TestSemiabiertoQueFallaVuelveAAbrir(t *testing.T) {
	d := nuevoDestino(t, http.StatusServiceUnavailable)
	tr := Nuevo("pagos", nil, ajustesPrueba)
	c := cliente(tr)
	for i := 0; i < 3; i++ {
		_, _ = pedir(c, d.srv.URL)
	}
	time.Sleep(60 * time.Millisecond)

	if got, _ := pedir(c, d.srv.URL); got != 503 {
		t.Fatalf("llamada de prueba = %d, se esperaba el 503 del destino", got)
	}
	if tr.Estado() != "abierto" {
		t.Errorf("estado = %s, se esperaba abierto otra vez", tr.Estado())
	}
	if got := d.llamadas.Load(); got != 4 {
		t.Errorf("llamadas al destino = %d, se esperaban 4", got)
	}
}

// Una llamada cancelada por el llamador no cuenta como fallo.
func TestCancelacionNoCuenta(t *testing.T) {
	lento := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		<-r.Context().Done()
	}))
	t.Cleanup(lento.Close)
	tr := Nuevo("pagos", nil, ajustesPrueba)
	c := cliente(tr)

	for i := 0; i < 5; i++ {
		ctx, cancel := context.WithCancel(context.Background())
		req, _ := http.NewRequestWithContext(ctx, http.MethodGet, lento.URL, nil)
		go func() { time.Sleep(5 * time.Millisecond); cancel() }()
		if _, err := c.Do(req); !errors.Is(err, context.Canceled) {
			t.Fatalf("err = %v, se esperaba context.Canceled", err)
		}
	}
	if tr.Estado() != "cerrado" {
		t.Errorf("estado = %s, se esperaba cerrado (las cancelaciones no cuentan)", tr.Estado())
	}
}

// Con el circuito abierto el cuerpo de la peticion se cierra igual (contrato
// de http.RoundTripper).
func TestAbiertoCierraElCuerpo(t *testing.T) {
	d := nuevoDestino(t, http.StatusServiceUnavailable)
	tr := Nuevo("pagos", nil, ajustesPrueba)
	c := cliente(tr)
	for i := 0; i < 3; i++ {
		_, _ = pedir(c, d.srv.URL)
	}

	cuerpo := &cuerpoVigilado{Reader: strings.NewReader(`{"a":1}`)}
	req, _ := http.NewRequest(http.MethodPost, d.srv.URL, cuerpo)
	if _, err := tr.RoundTrip(req); !errors.Is(err, ErrAbierto) {
		t.Fatalf("err = %v, se esperaba ErrAbierto", err)
	}
	if !cuerpo.cerrado {
		t.Error("el cuerpo de la peticion no se cerro")
	}
}

// cuerpoVigilado recuerda si alguien lo cerro.
type cuerpoVigilado struct {
	io.Reader
	cerrado bool
}

// Close marca el cuerpo como cerrado.
func (c *cuerpoVigilado) Close() error { c.cerrado = true; return nil }

// Un 503 marcado con HeaderDependencia (el Motor sin Pagos) no es una caida
// del destino: el circuito sigue cerrado y la respuesta llega igual.
func TestFalloDeOtraDependenciaNoCuenta(t *testing.T) {
	var llamadas atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		llamadas.Add(1)
		w.Header().Set(HeaderDependencia, "pagos")
		w.WriteHeader(http.StatusServiceUnavailable)
	}))
	t.Cleanup(srv.Close)
	tr := Nuevo("motor", nil, ajustesPrueba)
	c := cliente(tr)

	for i := 0; i < 5; i++ {
		if got, err := pedir(c, srv.URL); err != nil || got != 503 {
			t.Fatalf("llamada %d: estado=%d err=%v, se esperaba el 503 del destino", i+1, got, err)
		}
	}
	if tr.Estado() != "cerrado" || llamadas.Load() != 5 {
		t.Errorf("estado = %s, llamadas = %d; se esperaba cerrado y 5", tr.Estado(), llamadas.Load())
	}
}
