// Motor de apuestas de PoleBet (ArquiSoft).
//
// main solo arma las piezas y arranca el servidor. Cada modulo vive en su
// propio paquete bajo internal/ y registra sus rutas con Register(mux, ...),
// para que cada HU se agregue sin editar el codigo de las demas.
//
// Rutas (las /internal/* exigen X-Internal-Service-Token del Orquestador;
// el Gateway solo expone /api/ws hacia el motor):
//
//   - GET /, GET /health : identificacion y healthcheck (503 si MongoDB no responde)
//   - GET /ws : WebSocket para datos en vivo (exige X-User-Token, lo pone el Gateway)
//   - GET /posiciones : foto de posiciones (X-User-Token, HU-05 / HU2-14)
//   - GET /internal/posiciones : la misma foto para el Orquestador (HU2-14)
//   - POST /internal/apuestas : registra una apuesta (HU2-09)
//   - GET /internal/dinamica-actual : mercado dinamico vigente (HU2-08)
//   - GET /internal/torneos/{evento_id}/jugadores/{user_id} : fichas y puesto en vivo (HU2-11)
//
// Workers: estaticas (HU2-07), dinamicas (HU2-08), liquidacion (HU2-10),
// ranking (HU2-13), cierre del torneo (HU2-12), lectores de la carrera
// (HU2-14) y del visor (HU2-15). El motor solo lee MongoDB (lo escribe el
// Ingestor); los mercados y apuestas viven en Pagos y las fichas en Redis.
package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/arquisoft/motor/internal/apostar"
	"github.com/arquisoft/motor/internal/auth"
	"github.com/arquisoft/motor/internal/carrera"
	"github.com/arquisoft/motor/internal/cierre"
	"github.com/arquisoft/motor/internal/circuito"
	"github.com/arquisoft/motor/internal/config"
	"github.com/arquisoft/motor/internal/dinamicas"
	"github.com/arquisoft/motor/internal/estaticas"
	"github.com/arquisoft/motor/internal/fichas"
	"github.com/arquisoft/motor/internal/health"
	"github.com/arquisoft/motor/internal/httpx"
	"github.com/arquisoft/motor/internal/liquidar"
	"github.com/arquisoft/motor/internal/mongodb"
	"github.com/arquisoft/motor/internal/posiciones"
	"github.com/arquisoft/motor/internal/torneos"
	"github.com/arquisoft/motor/internal/visor"
	"github.com/arquisoft/motor/internal/ws"

	"github.com/redis/go-redis/v9"
)

func main() {
	cfg, err := config.Cargar()
	if err != nil {
		log.Fatalf("configuracion invalida: %v", err)
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	ctxConexion, cancel := context.WithTimeout(ctx, 10*time.Second)
	db, err := mongodb.Conectar(ctxConexion, cfg.MongoURI, cfg.MongoDB)
	cancel()
	if err != nil {
		log.Fatal(err)
	}
	log.Printf("conectado a MongoDB (base %s)", cfg.MongoDB)

	hub := ws.NuevoHub()
	go hub.Run(ctx)

	// C4 (P4): UN circuit breaker para todas las llamadas del Motor a Pagos.
	// Cada cliente de Pagos lo usa como transporte HTTP. Con Pagos caido, tras
	// 5 fallos seguidos las llamadas fallan al instante durante 30 s en vez de
	// esperar su timeout (2 a 10 s) en cada vuelta de cada worker; los workers
	// lo ven como un error de red y reintentan en la siguiente vuelta.
	haciaPagos := circuito.Nuevo("pagos", nil, circuito.Ajustes{})

	// HU2-11: almacen de fichas y ranking del torneo en Redis. Es opcional:
	// sin REDIS_URL el motor arranca igual y las apuestas de torneo no se
	// liquidan (quedan reintentables). Asi una demo sin torneo no necesita
	// Redis y el resto de HU no se ve afectado.
	torneo, hayTorneo, cerrarRedis := construirTorneo(ctx, cfg, hub, haciaPagos)
	if cerrarRedis != nil {
		defer cerrarRedis()
	}

	origenes := httpx.NuevosOrigenes(cfg.OrigenesPermitidos)

	// La identidad la firma Usuarios con su llave privada; el motor solo la
	// verifica con la publica (escenario 4). Contrato en internal/auth/contrato.go.
	llave, err := auth.LeerLlavePublica(cfg.IdentidadLlavePublica)
	if err != nil {
		log.Fatal(err)
	}
	validador, err := auth.NuevoValidador(llave)
	if err != nil {
		log.Fatal(err)
	}
	autenticador := auth.NuevoAutenticador(validador)

	mux := http.NewServeMux()
	health.Register(mux, db)
	ws.Register(mux, hub, autenticador, origenes.Permite)
	// HU2-14 lee la carrera del Ingestor en Mongo; HU2-09 usa la misma fuente
	// para guardar la vuelta de cada apuesta (bets.lap).
	fuenteCarrera := carrera.NuevaMongoFuente(db.DB)
	// HU2-09: POST /internal/apuestas, la llama el Orquestador. Con Redis, las
	// dinamicas de un inscrito van en fichas del torneo (almacen de HU2-11).
	pagosApostar := apostar.NuevoPagosHTTP(cfg.PagosBaseURL, cfg.TokenHaciaPagos)
	pagosApostar.Cliente.Transport = haciaPagos
	svcApostar := apostar.NuevoServicio(pagosApostar, cfg.MaxApuestaIndividual)
	if hayTorneo {
		svcApostar.Fichas = fichasApuesta{almacen: torneo.almacen}
	}
	svcApostar.Carrera = vueltaCarrera{fuente: fuenteCarrera}
	apostar.Register(mux, svcApostar, cfg.TokenDesdeOrquestador)
	// HU2-10: liquida los mercados del P2 (Pagos) que ya tienen opcion
	// ganadora: las individuales en tokens y, con Redis, las de torneo en
	// fichas (almacen de HU2-11). Sin Redis las de torneo esperan.
	pagosLiquidar := liquidar.NuevoPagosHTTP(cfg.PagosBaseURL, cfg.TokenHaciaPagos)
	pagosLiquidar.Cliente.Transport = haciaPagos
	workerP2 := liquidar.NuevoWorker(
		pagosLiquidar,
		avisoWS{hub: hub},
		5*time.Second,
	)
	// HU2-11: fichas y puesto en vivo de un jugador, para la pagina del
	// usuario que arma el Orquestador. Sin Redis la ruta responde 503.
	var jugadoresTorneo torneos.Jugadores
	if hayTorneo {
		workerP2.Fichas = torneo
		jugadoresTorneo = jugadorTorneo{almacen: torneo.almacen}
		// HU2-13: reenvia ranking_torneo de los torneos activos cada 5 s, para
		// quien recarga /carrera sin esperar al siguiente cambio de fichas.
		go torneo.difusor.Run(ctx, fichas.ReenvioRanking)
		// HU2-12: con la carrera finalizada y nada pendiente en Pagos, reparte
		// el botin y limpia Redis. Sin Redis no hay torneo que cerrar.
		pagosCierreFichas := fichas.NuevoPagosCierreHTTP(cfg.PagosBaseURL, cfg.TokenHaciaPagos)
		pagosCierreFichas.Cliente.Transport = haciaPagos
		pagosCierre := cierre.NuevoPagosHTTP(cfg.PagosBaseURL, cfg.TokenHaciaPagos)
		pagosCierre.Cliente.Transport = haciaPagos
		go cierre.NuevoWorker(
			cierreTorneo{adaptadorTorneo: torneo, pagos: pagosCierreFichas},
			pagosCierre,
			simulacionCarrera{fuente: fuenteCarrera},
			5*time.Second,
		).Run(ctx)
	}
	torneos.Register(mux, jugadoresTorneo, cfg.TokenDesdeOrquestador)
	go workerP2.Run(ctx)
	// HU2-08: el Gestor de mercados dinamicos lee la carrera que reproduce el
	// Ingestor (solo lectura, RNF-18) y guarda los mercados en Pagos. Todo se
	// decide con el tiempo de carrera (RNF-19); event_id = _id de la simulacion.
	pagosDinamicas := dinamicas.NuevoPagosHTTP(cfg.PagosBaseURL, cfg.TokenHaciaPagos)
	pagosDinamicas.Cliente.Transport = haciaPagos
	workerDinamicas := dinamicas.NuevoWorker(
		dinamicas.NuevoLectorMongo(db.DB),
		pagosDinamicas,
		difusionWS{hub: hub},
		cfg.VentanaApuestas,
		cfg.VentanaObservacion,
	)
	// GET /internal/dinamica-actual: la foto inicial del mercado dinamico, que
	// el Orquestador sirve al front sin esperar al reenvio del WebSocket.
	dinamicas.Register(mux, workerDinamicas, cfg.TokenDesdeOrquestador)
	go workerDinamicas.Run(ctx)

	// HU2-07: el Gestor de mercados estaticos lee las simulaciones del Ingestor
	// (solo lectura, RNF-18), crea el evento y abre el mercado "ganador" en
	// Pagos; al largar cierra las estaticas e inscripciones y arma las fichas
	// del torneo (HU2-11); al terminar resuelve con el ganador real. event_id =
	// _id de la simulacion (acordado con HU2-08).
	var torneoEstaticas estaticas.Torneo
	if hayTorneo {
		torneoEstaticas = torneo.almacen
	}
	pagosEstaticas := estaticas.NuevoPagosHTTP(cfg.PagosBaseURL, cfg.TokenHaciaPagos)
	pagosEstaticas.Cliente.Transport = haciaPagos
	go estaticas.NuevoWorker(
		estaticas.NuevoLectorMongo(db.DB),
		pagosEstaticas,
		torneoEstaticas,
	).Run(ctx)

	// HU-05: la reproduccion de HU-04 avisa al difusor, que mantiene el
	// tablero y difunde la foto de posiciones; GET /posiciones lee el tablero.
	tablero := posiciones.NuevoTablero()
	posiciones.Register(mux, tablero, autenticador.ExigirSesion, cfg.TokenDesdeOrquestador) // HU-05 / HU2-14
	// HU2-14: lee de Mongo la carrera que reproduce el Ingestor y alimenta el
	// tablero; cada cambio sale por WebSocket ("posiciones").
	go carrera.NuevoLector(
		fuenteCarrera,
		tableroEnVivo{posiciones.NuevoDifusor(tablero, hub)},
		500*time.Millisecond,
	).Run(ctx)
	// HU2-15: lee de Mongo el trazado y las coordenadas x/y de la carrera y
	// los difunde para el visor de pista ("pista" y "coordenadas").
	go visor.NuevoLector(visor.NuevaMongoFuente(db.DB), difusionWS{hub: hub}, 250*time.Millisecond).Run(ctx)

	srv := &http.Server{
		Addr:              ":" + cfg.HTTPPort,
		Handler:           httpx.CORS(origenes, mux),
		ReadHeaderTimeout: 5 * time.Second,
	}

	go func() {
		<-ctx.Done()
		log.Println("apagando el motor...")
		ctxApagado, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		_ = srv.Shutdown(ctxApagado)
	}()

	log.Printf("motor escuchando en %s", srv.Addr)
	if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Fatalf("servidor HTTP termino: %v", err)
	}

	ctxCierre, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := db.Cerrar(ctxCierre); err != nil {
		log.Printf("error al cerrar MongoDB: %v", err)
	}
}

// construirTorneo arma el almacen de fichas del torneo sobre Redis (HU2-11) y
// el adaptador que el worker de liquidacion (HU2-10) usa para pagar en
// fichas. Sin REDIS_URL (o con Redis caido) devuelve ok=false: el motor
// funciona sin torneo. El tercer valor cierra la conexion al apagar.
// haciaPagos es el circuito compartido hacia Pagos (C4) para leer el botin.
func construirTorneo(ctx context.Context, cfg config.Config, hub *ws.Hub, haciaPagos http.RoundTripper) (adaptadorTorneo, bool, func()) {
	if cfg.RedisURL == "" {
		log.Println("HU2-11: sin REDIS_URL, el torneo en fichas queda deshabilitado")
		return adaptadorTorneo{}, false, nil
	}
	opts, err := redis.ParseURL(cfg.RedisURL)
	if err != nil {
		log.Printf("HU2-11: REDIS_URL invalida, torneo deshabilitado: %v", err)
		return adaptadorTorneo{}, false, nil
	}
	rdb := redis.NewClient(opts)
	ctxPing, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	if err := rdb.Ping(ctxPing).Err(); err != nil {
		log.Printf("HU2-11: Redis no responde, torneo deshabilitado: %v", err)
		_ = rdb.Close()
		return adaptadorTorneo{}, false, nil
	}
	log.Println("HU2-11: conectado a Redis para fichas y ranking del torneo")

	// Las claves del torneo expiran a las 24 h por si el cierre (HU2-12) no
	// llega a limpiarlas; una carrera dura minutos, asi que no afecta la demo.
	almacen := fichas.NuevoAlmacen(fichas.NuevoRedisStore(rdb, 24*time.Hour))
	difusor := fichas.NuevoDifusor(almacen, hub, fichas.ParametrosTorneo{
		FichasIniciales: cfg.FichasIniciales,
		MinWagerPct:     cfg.MinApostadoPct,
	})
	// El botin de cada evento (events.pot) lo da Pagos; el difusor lo guarda.
	pagosBotin := fichas.NuevoPagosBotinHTTP(cfg.PagosBaseURL, cfg.TokenHaciaPagos)
	pagosBotin.Cliente.Transport = haciaPagos
	difusor.Pagos = pagosBotin
	return adaptadorTorneo{almacen: almacen, difusor: difusor}, true, func() { _ = rdb.Close() }
}

// adaptadorTorneo cumple liquidar.Fichas traduciendo entre el worker de
// HU2-10 y el almacen de fichas (HU2-11). Vive en main porque conecta dos
// paquetes que no deben conocerse entre si (fichas no importa liquidar).
type adaptadorTorneo struct {
	almacen *fichas.Almacen
	difusor *fichas.Difusor
}

// LiquidarApuesta cumple liquidar.Fichas (HU2-10 con los mercados del P2).
// Solo la reserva inexistente (Redis respondio) es ErrSinReserva; el resto
// son fallos de conexion que el worker reintenta.
func (a adaptadorTorneo) LiquidarApuesta(ctx context.Context, eventoID, apuestaID string, gano bool, multiplicador float64) (liquidar.FichasTorneo, error) {
	res, err := a.almacen.LiquidarYUbicar(ctx, eventoID, apuestaID, gano, multiplicador)
	if errors.Is(err, fichas.ErrJugadorNoInscrito) {
		return liquidar.FichasTorneo{}, liquidar.ErrSinReserva
	}
	if err != nil {
		return liquidar.FichasTorneo{}, err
	}
	return liquidar.FichasTorneo{Ganadas: res.FichasGanadas, Total: res.FichasTotal, Puesto: res.Puesto}, nil
}

func (a adaptadorTorneo) Difundir(ctx context.Context, eventoID string) {
	a.difusor.Difundir(ctx, eventoID)
}

// cierreTorneo cumple cierre.Torneos sobre el almacen de fichas (HU2-12).
type cierreTorneo struct {
	adaptadorTorneo
	pagos fichas.PagosCierre
}

func (c cierreTorneo) EventosActivos(ctx context.Context) ([]string, error) {
	return c.almacen.EventosActivos(ctx)
}

func (c cierreTorneo) DifundirRanking(ctx context.Context, eventoID string) {
	c.difusor.Difundir(ctx, eventoID)
}

func (c cierreTorneo) Cerrar(ctx context.Context, eventoID string) error {
	_, err := c.almacen.CerrarTorneo(ctx, eventoID, c.pagos)
	return err
}

// simulacionCarrera cumple cierre.Carrera con la fuente de HU2-14.
type simulacionCarrera struct {
	fuente *carrera.MongoFuente
}

func (s simulacionCarrera) EstadoSimulacion(ctx context.Context, carreraID string) (string, bool, error) {
	sim, ok, err := s.fuente.SimulacionDe(ctx, carreraID)
	return sim.Estado, ok, err
}

// tableroEnVivo adapta el Difusor de HU-05 a carrera.Tablero (HU2-14). El
// paquete carrera no importa posiciones ni ws para poder probarse sin ellos.
type tableroEnVivo struct {
	difusor *posiciones.Difusor
}

func (t tableroEnVivo) Iniciar(carreraID string, pilotos []carrera.Piloto) {
	datos := make([]posiciones.PilotoCarrera, 0, len(pilotos))
	for _, p := range pilotos {
		datos = append(datos, posiciones.PilotoCarrera{Numero: p.Numero, Nombre: p.Nombre, Codigo: p.Codigo, Equipo: p.Equipo, Color: p.Color})
	}
	t.difusor.Iniciar(carreraID, datos, map[int]int{})
}

func (t tableroEnVivo) Aplicar(cambios map[int]int, vuelta carrera.Vuelta) {
	t.difusor.Aplicar(cambios, vuelta.Actual, vuelta.Total)
}

func (t tableroEnVivo) Reenviar() {
	t.difusor.Reenviar()
}

// avisoWS adapta el Hub del WebSocket a liquidar.Avisador (HU2-10). El
// paquete liquidar no importa ws para poder probarse sin dependencias.
type avisoWS struct {
	hub *ws.Hub
}

func (a avisoWS) EnviarA(userID, tipo string, payload any) error {
	return a.hub.EnviarA(userID, ws.Mensaje{Type: tipo, Payload: payload})
}

// vueltaCarrera cumple apostar.Carrera con la fuente de HU2-14: la vuelta de
// la simulacion en curso (simulaciones.vuelta_actual). Antes de la largada o
// con la carrera terminada no hay vuelta y bets.lap queda nula.
//
// No compara la carrera de la simulacion con la del evento del mercado: RF-22
// solo permite una simulacion a la vez, asi que la que esta en curso es la
// del evento.
type vueltaCarrera struct {
	fuente *carrera.MongoFuente
}

func (v vueltaCarrera) VueltaActual(ctx context.Context) (int, bool, error) {
	sim, ok, err := v.fuente.SimulacionActual(ctx)
	if err != nil || !ok || sim.Estado != "en_curso" || sim.Vuelta.Actual <= 0 {
		return 0, false, err
	}
	return sim.Vuelta.Actual, true, nil
}

// difusionWS adapta el Hub a dinamicas.Difusor (HU2-08), por la misma razon
// que avisoWS.
type difusionWS struct {
	hub *ws.Hub
}

func (d difusionWS) Difundir(tipo string, payload any) error {
	return d.hub.Difundir(ws.Mensaje{Type: tipo, Payload: payload})
}

// fichasApuesta cumple apostar.Fichas sobre el almacen de fichas (HU2-09 con
// HU2-11). Vive en main por la misma razon que adaptadorTorneo.
type fichasApuesta struct {
	almacen *fichas.Almacen
}

// Jugador busca al usuario entre los inscritos del torneo. Usa Estados y no
// EstadoDe porque EstadoDe recalcula y agregaria al ranking a quien no esta
// inscrito.
func (f fichasApuesta) Jugador(ctx context.Context, eventoID, userID string) (apostar.EstadoFichas, bool, error) {
	estados, err := f.almacen.Estados(ctx, eventoID)
	if err != nil {
		return apostar.EstadoFichas{}, false, fmt.Errorf("%w: fichas: %v", apostar.ErrPagosNoDisponible, err)
	}
	for _, e := range estados {
		if e.UsuarioID == userID {
			return apostar.EstadoFichas{Fichas: e.Fichas, Apostado: e.Apostado}, true, nil
		}
	}
	return apostar.EstadoFichas{}, false, nil
}

func (f fichasApuesta) Reservar(ctx context.Context, eventoID string, r apostar.ReservaFichas) (apostar.EstadoFichas, error) {
	e, err := f.almacen.ReservarApuesta(ctx, eventoID, fichas.Reserva{
		ApuestaID: r.ApuestaID,
		UsuarioID: r.UserID,
		Monto:     r.Monto,
		Opcion:    r.Opcion,
		Multiplic: r.Multiplicador,
	})
	switch {
	case err == nil:
		return apostar.EstadoFichas{Fichas: e.Fichas, Apostado: e.Apostado}, nil
	case errors.Is(err, fichas.ErrFichasInsuficientes):
		return apostar.EstadoFichas{}, apostar.ErrFichasInsuficientes
	case errors.Is(err, fichas.ErrReservaIncompatible):
		return apostar.EstadoFichas{}, apostar.ErrYaApostaste
	case errors.Is(err, fichas.ErrPeticionInvalida):
		return apostar.EstadoFichas{}, apostar.ErrPeticionInvalida
	default: // torneo no activo (se cerro entre la consulta y la reserva) o Redis caido
		return apostar.EstadoFichas{}, fmt.Errorf("%w: fichas: %v", apostar.ErrPagosNoDisponible, err)
	}
}

// jugadorTorneo cumple torneos.Jugadores sobre el almacen de fichas (HU2-11).
// Vive en main por la misma razon que adaptadorTorneo.
type jugadorTorneo struct {
	almacen *fichas.Almacen
}

func (j jugadorTorneo) Jugador(ctx context.Context, eventoID, userID string) (torneos.Jugador, bool, error) {
	e, puesto, ok, err := j.almacen.Jugador(ctx, eventoID, userID)
	if err != nil || !ok {
		return torneos.Jugador{}, false, err
	}
	return torneos.Jugador{Fichas: e.Fichas, Puesto: puesto, FichasApostadas: e.Apostado}, true, nil
}
