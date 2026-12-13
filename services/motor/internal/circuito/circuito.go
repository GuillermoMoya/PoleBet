// Package circuito pone un circuit breaker delante de las llamadas HTTP a un
// servicio interno (escenario C4 del P4, tactica Detect faults / Prevent
// faults). Es un http.RoundTripper: el cliente HTTP lo usa como transporte y
// el resto del codigo no cambia.
//
// Estados (sony/gobreaker):
//
//	cerrado      las llamadas pasan; se cuentan los fallos seguidos
//	abierto      tras FallosParaAbrir fallos seguidos: ninguna llamada sale,
//	             fallan al instante con ErrAbierto durante TiempoAbierto
//	semiabierto  pasado ese tiempo, deja salir UNA llamada de prueba: si
//	             responde, vuelve a cerrado; si falla, vuelve a abierto
//
// Cuenta como fallo lo mismo que el cliente interno considera "no pudo
// atender": error de red, timeout y respuestas 502, 503 y 504. Un 4xx o un
// 500 son respuestas del servicio y no abren el circuito. Tampoco un 5xx con
// el header HeaderDependencia: el destino respondio, el caido es otro. Si el llamador
// cancela la peticion (el jugador se fue, el motor se apaga), esa llamada no
// cuenta ni como fallo ni como exito.
//
// Cada cambio de estado queda en el log.
//
// En el Motor hay UN solo circuito hacia Pagos, compartido por todos sus
// clientes (apostar, liquidar, estaticas, dinamicas, cierre y fichas): todos
// hablan con el mismo servicio, asi que lo que aprende uno les sirve a todos.
// Es el mismo paquete que services/orquestador/internal/circuito; esta
// copiado porque el Motor y el Orquestador son modulos de Go distintos.
package circuito

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	"time"

	"github.com/sony/gobreaker/v2"
)

// ErrAbierto: el circuito no dejo salir la llamada. El servicio se considera
// caido y no tiene sentido reintentar hasta que pase TiempoAbierto.
var ErrAbierto = errors.New("circuito abierto")

const (
	// FallosParaAbrir: fallos seguidos que abren el circuito.
	FallosParaAbrir = 5
	// TiempoAbierto: cuanto tiempo se queda abierto antes de probar de nuevo.
	TiempoAbierto = 30 * time.Second

	// HeaderDependencia lo pone un servicio en su 5xx cuando el que fallo es
	// OTRO servicio del que depende (el Motor cuando no alcanza a Pagos o a
	// Redis). El destino si respondio, asi que no cuenta como fallo suyo; el
	// otro servicio ya tiene su propio circuito. Sin esto, Pagos caido abriria
	// tambien el circuito Orquestador -> Motor y cortaria las posiciones.
	HeaderDependencia = "X-Dependencia-Caida"
)

// Ajustes permite cambiar los umbrales (las pruebas usan tiempos cortos). Un
// campo en cero toma el valor por defecto.
type Ajustes struct {
	FallosParaAbrir uint32
	TiempoAbierto   time.Duration
}

// Transporte es un http.RoundTripper con circuit breaker.
type Transporte struct {
	base http.RoundTripper
	cb   *gobreaker.CircuitBreaker[*http.Response]
}

// Nuevo envuelve base (nil = http.DefaultTransport) con un circuito llamado
// nombre, que es el destino y sale en el log ("pagos", "usuarios:8001").
func Nuevo(nombre string, base http.RoundTripper, a Ajustes) *Transporte {
	if base == nil {
		base = http.DefaultTransport
	}
	if a.FallosParaAbrir == 0 {
		a.FallosParaAbrir = FallosParaAbrir
	}
	if a.TiempoAbierto == 0 {
		a.TiempoAbierto = TiempoAbierto
	}
	ajustes := gobreaker.Settings{
		Name:        nombre,
		MaxRequests: 1, // una sola llamada de prueba en semiabierto
		Timeout:     a.TiempoAbierto,
		// Abre con N fallos SEGUIDOS: un exito en medio reinicia la cuenta.
		ReadyToTrip: func(c gobreaker.Counts) bool {
			return c.ConsecutiveFailures >= a.FallosParaAbrir
		},
		// Una cancelacion del llamador no dice nada de la salud del destino.
		IsExcluded: func(err error) bool {
			var c cancelada
			return errors.As(err, &c)
		},
		OnStateChange: func(nombre string, de, hacia gobreaker.State) {
			log.Printf("circuito hacia %s: %s -> %s", nombre, Estado(de), Estado(hacia))
		},
	}
	return &Transporte{base: base, cb: gobreaker.NewCircuitBreaker[*http.Response](ajustes)}
}

// RoundTrip manda la peticion si el circuito lo permite. Con el circuito
// abierto (o con la prueba de semiabierto ya en curso) devuelve un error que
// envuelve ErrAbierto sin tocar la red.
func (t *Transporte) RoundTrip(req *http.Request) (*http.Response, error) {
	resp, err := t.cb.Execute(func() (*http.Response, error) {
		resp, err := t.base.RoundTrip(req)
		switch {
		case err != nil && errors.Is(req.Context().Err(), context.Canceled):
			return nil, cancelada{err}
		case err != nil:
			return nil, err
		case caido(resp.StatusCode) && resp.Header.Get(HeaderDependencia) == "":
			// Se devuelve la respuesta igual: el llamador decide que hacer
			// con el 503; el error solo le dice al circuito que fue un fallo.
			return resp, estadoCaido(resp.StatusCode)
		}
		return resp, nil
	})

	var c cancelada
	var e estadoCaido
	switch {
	case errors.Is(err, gobreaker.ErrOpenState), errors.Is(err, gobreaker.ErrTooManyRequests):
		// El contrato de RoundTripper pide cerrar el cuerpo aunque no se envie.
		if req.Body != nil {
			_ = req.Body.Close()
		}
		return nil, fmt.Errorf("%w hacia %s", ErrAbierto, t.cb.Name())
	case errors.As(err, &e):
		return resp, nil
	case errors.As(err, &c):
		return nil, c.err
	}
	return resp, err
}

// Estado devuelve el estado actual en espanol (para logs y pruebas).
func (t *Transporte) Estado() string {
	return Estado(t.cb.State())
}

// Estado traduce el estado de gobreaker al nombre que usa la documentacion.
func Estado(s gobreaker.State) string {
	switch s {
	case gobreaker.StateClosed:
		return "cerrado"
	case gobreaker.StateOpen:
		return "abierto"
	case gobreaker.StateHalfOpen:
		return "semiabierto"
	}
	return s.String()
}

// caido: el destino (o un proxy delante) dice que no puede atender ahora.
// Son los mismos estados que el cliente interno reintenta.
func caido(estado int) bool {
	return estado == http.StatusBadGateway ||
		estado == http.StatusServiceUnavailable ||
		estado == http.StatusGatewayTimeout
}

// estadoCaido marca como fallo una respuesta 502/503/504 que si llego.
type estadoCaido int

// Error describe el estado que se conto como fallo.
func (e estadoCaido) Error() string { return fmt.Sprintf("respondio %d", int(e)) }

// cancelada envuelve el error de una llamada que el llamador cancelo.
type cancelada struct{ err error }

// Error devuelve el error original de la llamada cancelada.
func (c cancelada) Error() string { return c.err.Error() }
