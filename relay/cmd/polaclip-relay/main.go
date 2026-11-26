// polaclip-relay is the PolaClip Sync Protocol v3 blind relay
// (PROTOCOL_V3.md v3.0-rc3, §4–§11). Zero third-party dependencies.
//
// The relay only ever sees E2EE envelopes (§4): it authenticates every
// request with per-device HMAC signatures (§5), keeps a persisted single-owner
// device registry with a permanent revocation list and per-device mailboxes
// (§6, §10.2), relays windowed invite pairing (§7) and enforces the
// private / public operating profiles (§10.5). Clip content lives only in
// memory and is never logged or written to disk. There is no v1/v2
// compatibility path: no bearer tokens, no plaintext clips, no auto-provision.
package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/netip"
	"os"
	"os/signal"
	"runtime/debug"
	"syscall"
	"time"
)

const (
	serviceName = "polaclip-relay"
	buildInfo   = "protocol 3 (PROTOCOL_V3 v3.0-rc3)"
)

func main() {
	cfg, version, err := parseConfig(os.Args[1:], os.Stderr)
	if version {
		fmt.Println(serviceName, buildInfo)
		return
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "polaclip-relay:", err)
		os.Exit(2)
	}
	if os.Getenv("GOMEMLIMIT") == "" {
		debug.SetMemoryLimit(640 << 20)
	}
	log.SetFlags(log.LstdFlags | log.LUTC)
	warnLoopbackPublicProxy(cfg, log.Default())

	s, err := newServer(cfg, time.Now)
	if err != nil {
		log.Fatalf("state: %v", err)
	}
	mk := func(h http.Handler) *http.Server {
		srv := &http.Server{Handler: h, ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 120 * time.Second, MaxHeaderBytes: 32 << 10}
		srv.RegisterOnShutdown(s.closeAll)
		return srv
	}
	srv := mk(s.handler())
	ln, err := net.Listen("tcp", cfg.Listen)
	if err != nil {
		log.Fatalf("listen: %v", err)
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	go s.janitor(ctx, time.Minute)

	errc := make(chan error, 2)
	go func() { errc <- srv.Serve(ln) }()
	var adminSrv *http.Server
	if cfg.AdminListen != "" {
		aln, err := net.Listen("tcp", cfg.AdminListen)
		if err != nil {
			log.Fatalf("admin listen: %v", err)
		}
		adminSrv = mk(s.adminHandler())
		go func() { errc <- adminSrv.Serve(aln) }()
		log.Printf("admin listener on %s", aln.Addr())
	}
	log.Printf("%s %s listening on %s (profile=%s rooms=%s base-path=%q)", serviceName, buildInfo, ln.Addr(), cfg.Profile, cfg.Rooms, cfg.BasePath)

	select {
	case err := <-errc:
		if !errors.Is(err, http.ErrServerClosed) {
			log.Fatalf("serve: %v", err)
		}
	case <-ctx.Done():
		sctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = srv.Shutdown(sctx)
		if adminSrv != nil {
			_ = adminSrv.Shutdown(sctx)
		}
		log.Printf("shutdown complete")
	}
}

// warnLoopbackPublicProxy warns when a public relay is expected to sit behind
// a reverse proxy but has no trusted proxy configuration for client IP quotas.
func warnLoopbackPublicProxy(cfg Config, logger *log.Logger) {
	if !loopbackPublicListen(cfg.Profile, cfg.Listen) || len(cfg.TrustedProxy) != 0 {
		return
	}
	logger.Printf("WARNING: profile=public is listening on loopback address %q without -trusted-proxy; behind a reverse proxy all clients will appear as loopback and share one IP quota. Pass -trusted-proxy=<CIDR[,CIDR...]>.", cfg.Listen)
}

func loopbackPublicListen(profile, listen string) bool {
	if profile != "public" {
		return false
	}
	host, _, err := net.SplitHostPort(listen)
	if err != nil {
		return false
	}
	if host == "localhost" {
		return true
	}
	ip, err := netip.ParseAddr(host)
	return err == nil && ip.IsLoopback()
}
