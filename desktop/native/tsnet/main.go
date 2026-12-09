package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"os/signal"
	"strings"
	"sync"
	"syscall"
	"time"

	"tailscale.com/client/local"
	"tailscale.com/ipn"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/tsnet"
)

type emitter struct {
	mu  sync.Mutex
	enc *json.Encoder
}

func newEmitter() *emitter {
	enc := json.NewEncoder(os.Stdout)
	enc.SetEscapeHTML(false)
	return &emitter{enc: enc}
}

func (e *emitter) emit(ev Event) {
	e.mu.Lock()
	defer e.mu.Unlock()
	_ = e.enc.Encode(ev)
}

type helper struct {
	out *emitter

	mu         sync.Mutex
	ctx        context.Context
	cancel     context.CancelFunc
	server     *tsnet.Server
	lc         *local.Client
	proxy      *PortProxy
	basePort   int
	hostname   string
	lastAuth   string
	watchWG    sync.WaitGroup
}

func newHelper(out *emitter) *helper {
	return &helper{
		out:   out,
		proxy: &PortProxy{},
	}
}

func (h *helper) emitError(err error) {
	if err == nil {
		return
	}
	h.out.emit(Event{Type: "error", Message: err.Error()})
}

func (h *helper) start(cmd Command) {
	h.stop()

	stateDir := strings.TrimSpace(cmd.StateDir)
	if stateDir == "" {
		h.emitError(errors.New("stateDir is required"))
		return
	}
	if _, err := AllowedPorts(cmd.BasePort); err != nil {
		h.emitError(err)
		return
	}
	if err := os.MkdirAll(stateDir, 0o700); err != nil {
		h.emitError(fmt.Errorf("create state directory: %w", err))
		return
	}

	hostname := SanitizeHostname(cmd.Hostname)
	ctx, cancel := context.WithCancel(context.Background())

	srv := &tsnet.Server{
		Dir:       stateDir,
		Hostname:  hostname,
		Ephemeral: false,
		UserLogf: func(format string, args ...any) {
			log.Printf(format, args...)
		},
		Logf: func(string, ...any) {},
	}

	h.mu.Lock()
	h.ctx = ctx
	h.cancel = cancel
	h.server = srv
	h.proxy = &PortProxy{}
	h.basePort = cmd.BasePort
	h.hostname = hostname
	h.lastAuth = ""
	h.mu.Unlock()

	h.out.emit(Event{Type: "status", Phase: "starting", Hostname: hostname})

	if err := srv.Start(); err != nil {
		h.emitError(fmt.Errorf("start tsnet server: %w", err))
		h.stop()
		return
	}

	lc, err := srv.LocalClient()
	if err != nil {
		h.emitError(fmt.Errorf("create local client: %w", err))
		h.stop()
		return
	}

	h.mu.Lock()
	if h.server != srv {
		h.mu.Unlock()
		return
	}
	h.lc = lc
	h.mu.Unlock()

	h.watchWG.Add(2)
	go h.watchLoop(ctx, srv, lc)
	go h.pollLoop(ctx, lc)
	h.refreshStatus()
}

func (h *helper) watchLoop(ctx context.Context, srv *tsnet.Server, lc *local.Client) {
	defer h.watchWG.Done()
	for ctx.Err() == nil {
		watcher, err := lc.WatchIPNBus(ctx, ipn.NotifyInitialState|ipn.NotifyInitialStatus)
		if err != nil {
			if ctx.Err() != nil {
				return
			}
			time.Sleep(500 * time.Millisecond)
			continue
		}
		for {
			n, err := watcher.Next()
			if err != nil {
				_ = watcher.Close()
				break
			}
			if n.ErrMessage != nil && *n.ErrMessage != "" {
				h.emitError(errors.New(*n.ErrMessage))
			}
			if n.BrowseToURL != nil && *n.BrowseToURL != "" {
				h.emitAuthURL(*n.BrowseToURL, false)
			}
			if n.State != nil || n.LoginFinished != nil || n.BrowseToURL != nil {
				h.refreshStatus()
			}
		}
	}
	_ = srv
}

func (h *helper) pollLoop(ctx context.Context, lc *local.Client) {
	defer h.watchWG.Done()
	ticker := time.NewTicker(10 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			if lc != nil {
				h.refreshStatus()
			}
		}
	}
}

func (h *helper) emitAuthURL(url string, force bool) {
	if url == "" {
		return
	}
	h.mu.Lock()
	shouldEmit := force || url != h.lastAuth
	if shouldEmit {
		h.lastAuth = url
	}
	h.mu.Unlock()
	if shouldEmit {
		h.out.emit(Event{Type: "auth_url", URL: url})
	}
}

func (h *helper) login() {
	h.mu.Lock()
	ctx := h.ctx
	lc := h.lc
	h.lastAuth = ""
	h.mu.Unlock()

	if lc == nil || ctx == nil {
		h.emitError(errors.New("remote access service is not running"))
		return
	}

	reqCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	if err := lc.StartLoginInteractive(reqCtx); err != nil {
		h.emitError(fmt.Errorf("start login: %w", err))
		return
	}
	st, err := lc.Status(reqCtx)
	if err == nil && st != nil && st.AuthURL != "" {
		h.emitAuthURL(st.AuthURL, true)
	}
	h.refreshStatus()
}

func (h *helper) logout() {
	h.mu.Lock()
	ctx := h.ctx
	lc := h.lc
	proxy := h.proxy
	h.lastAuth = ""
	h.mu.Unlock()

	if proxy != nil {
		_ = proxy.Close()
	}
	if lc == nil || ctx == nil {
		h.out.emit(Event{Type: "status", Phase: "stopped"})
		return
	}

	reqCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	if err := lc.Logout(reqCtx); err != nil {
		h.emitError(fmt.Errorf("logout: %w", err))
		return
	}
	h.refreshStatus()
}

func (h *helper) refreshStatus() {
	h.mu.Lock()
	ctx := h.ctx
	srv := h.server
	lc := h.lc
	proxy := h.proxy
	basePort := h.basePort
	hostname := h.hostname
	h.mu.Unlock()

	if lc == nil || ctx == nil || srv == nil {
		h.out.emit(Event{Type: "status", Phase: "stopped"})
		return
	}

	reqCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	st, err := lc.Status(reqCtx)
	if err != nil || st == nil {
		if ctx.Err() == nil && err != nil {
			h.emitError(fmt.Errorf("query status: %w", err))
		}
		return
	}

	ev := statusToEvent(st, hostname)
	if ev.Phase == "running" && ev.IP != "" {
		if err := proxy.Start(ctx, srv, basePort, tailscaleBindIPs(st, ev.IP)); err != nil {
			h.emitError(err)
			ev.Phase = "error"
			ev.Message = err.Error()
		}
	} else if proxy != nil {
		_ = proxy.Close()
	}

	if st.AuthURL != "" && (ev.Phase == "needs_login" || ev.Phase == "needs_machine_auth") {
		h.emitAuthURL(st.AuthURL, false)
	}

	h.out.emit(ev)
}

func tailscaleBindIPs(st *ipnstate.Status, fallbackIP string) []string {
	var ips []string
	if st != nil {
		for _, ip := range st.TailscaleIPs {
			if ip.IsValid() && !ip.IsUnspecified() {
				ips = append(ips, ip.String())
			}
		}
		if st.Self != nil {
			for _, ip := range st.Self.TailscaleIPs {
				if ip.IsValid() && !ip.IsUnspecified() {
					ips = append(ips, ip.String())
				}
			}
		}
	}
	if len(ips) == 0 && fallbackIP != "" {
		ips = append(ips, fallbackIP)
	}
	return ips
}

func statusToEvent(st *ipnstate.Status, fallbackHostname string) Event {
	ev := Event{
		Type:     "status",
		Hostname: fallbackHostname,
	}
	switch st.BackendState {
	case "Running":
		ev.Phase = "running"
	case "NeedsLogin":
		ev.Phase = "needs_login"
	case "NeedsMachineAuth":
		ev.Phase = "needs_machine_auth"
	case "Starting", "NoState":
		ev.Phase = "starting"
	default:
		ev.Phase = "stopped"
	}

	for _, ip := range st.TailscaleIPs {
		if ip.Is4() {
			ev.IP = ip.String()
			break
		}
	}
	if st.Self != nil {
		if st.Self.HostName != "" {
			ev.Hostname = st.Self.HostName
		}
		if st.Self.DNSName != "" {
			ev.DNSName = strings.TrimSuffix(st.Self.DNSName, ".")
		}
		if ev.IP == "" {
			for _, ip := range st.Self.TailscaleIPs {
				if ip.Is4() {
					ev.IP = ip.String()
					break
				}
			}
		}
	}

	hasDirect := false
	hasRelay := false
	for _, peer := range st.Peer {
		if peer == nil || !peer.Active {
			continue
		}
		if peer.CurAddr != "" {
			hasDirect = true
		} else if peer.Relay != "" {
			hasRelay = true
		}
	}
	switch {
	case hasDirect:
		ev.ConnectionMode = "direct"
	case hasRelay:
		ev.ConnectionMode = "relay"
	case ev.Phase == "running":
		ev.ConnectionMode = "idle"
	}
	return ev
}

func (h *helper) stop() {
	h.mu.Lock()
	cancel := h.cancel
	srv := h.server
	proxy := h.proxy
	h.ctx = nil
	h.cancel = nil
	h.server = nil
	h.lc = nil
	h.lastAuth = ""
	h.mu.Unlock()

	if cancel != nil {
		cancel()
	}
	if proxy != nil {
		_ = proxy.Close()
	}
	if srv != nil {
		_ = srv.Close()
	}
	h.watchWG.Wait()
	h.out.emit(Event{Type: "status", Phase: "stopped"})
}

func main() {
	log.SetOutput(os.Stderr)
	out := newEmitter()
	h := newHelper(out)

	sigCh := make(chan os.Signal, 2)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
	go func() {
		<-sigCh
		h.stop()
		os.Exit(0)
	}()

	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 0, 16*1024), 1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}
		var cmd Command
		if err := json.Unmarshal([]byte(line), &cmd); err != nil {
			h.emitError(fmt.Errorf("invalid command: %w", err))
			continue
		}
		switch cmd.Type {
		case "start":
			h.start(cmd)
		case "login":
			h.login()
		case "logout":
			h.logout()
		case "status":
			h.refreshStatus()
		case "stop":
			h.stop()
			return
		default:
			h.emitError(fmt.Errorf("unknown command %q", cmd.Type))
		}
	}
	h.stop()
}
