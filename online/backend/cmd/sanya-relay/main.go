package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"sanya-relay/internal/relay"
)

func main() {
	showVersion := flag.Bool("version", false, "print version and exit")
	flag.Parse()
	if *showVersion {
		fmt.Printf("sanya-relay %s (ws protocol %d)\n", relay.Version, relay.ProtocolVersion)
		return
	}

	cfg, err := relay.LoadConfig()
	if err != nil {
		fmt.Fprintf(os.Stderr, "configuration error: %v\n", err)
		os.Exit(2)
	}
	logger := slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: slog.LevelInfo}))
	app, err := relay.NewApp(cfg, logger)
	if err != nil {
		logger.Error("startup_failed", "err", err)
		os.Exit(1)
	}
	ln, err := net.Listen("tcp", cfg.Addr)
	if err != nil {
		logger.Error("listen_failed", "addr", cfg.Addr, "err", err)
		_ = app.Close()
		os.Exit(1)
	}

	httpServer := &http.Server{
		Handler:           app.Handler(),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      15 * time.Second,
		IdleTimeout:       60 * time.Second,
		MaxHeaderBytes:    64 << 10,
		ErrorLog:          slog.NewLogLogger(logger.Handler(), slog.LevelWarn),
	}
	serverErr := make(chan error, 1)
	go func() {
		err := httpServer.Serve(ln)
		if err != nil && !errors.Is(err, http.ErrServerClosed) {
			serverErr <- err
			return
		}
		serverErr <- nil
	}()
	logger.Info("listening",
		"addr", ln.Addr().String(),
		"version", relay.Version,
		"protocol", relay.ProtocolVersion,
		"db", cfg.DBPath,
		"cookie_secure", cfg.CookieSecure,
	)

	sigCtx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	select {
	case <-sigCtx.Done():
		logger.Info("shutdown_signal_received")
	case err := <-serverErr:
		if err != nil {
			logger.Error("http_server_failed", "err", err)
		}
		if closeErr := app.Close(); closeErr != nil {
			logger.Error("app_close_failed", "err", closeErr)
		}
		if err != nil {
			os.Exit(1)
		}
		return
	}

	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := httpServer.Shutdown(shutdownCtx); err != nil {
		logger.Error("http_shutdown_failed", "err", err)
		_ = httpServer.Close()
	}
	if err := app.Close(); err != nil {
		logger.Error("app_close_failed", "err", err)
		os.Exit(1)
	}
	logger.Info("shutdown_complete")
}
