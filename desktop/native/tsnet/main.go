package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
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
	return newEmitterWithWriter(os.Stdout)
}

func newEmitterWithWriter(w io.Writer) *emitter {
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	return &emitter{enc: enc}
}

func (e *emitter) emit(ev Event) {
	e.mu.Lock()
	defer e.mu.Unlock()
	_ = e.enc.Encode(ev)
}

// tsnetNode abstracts *tsnet.Server for unit testing.
type tsnetNode interface {
	PacketListener
	Dialer
	Close() error
}

// statusClient abstracts *local.Client for unit testing.
type statusClient interface {
	Status(ctx context.Context) (*ipnstate.Status, error)
	StartLoginInteractive(ctx context.Context) error
	Logout(ctx context.Context) error
	WatchIPNBus(ctx context.Context, mask ipn.NotifyWatchOpt) (*local.IPNBusWatcher, error)
}

type helper struct {
	out *emitter

	proxyMu sync.Mutex // Serializes inbound proxy.Start/Close with hosting state transitions; always lock before mu.

	mu             sync.Mutex
	ctx            context.Context
	cancel         context.CancelFunc
	server         tsnetNode
	lc             statusClient
	proxy          *PortProxy
	outbound       *OutboundProxy
	basePort       int
	wgPort         uint16
	hostname       string
	hostingEnabled bool
	lastAuth       string
	lastPeersJSON  string
	watchWG        sync.WaitGroup
}

func newHelper(out *emitter) *helper {
	return &helper{
		out:            out,
		proxy:          &PortProxy{},
		outbound:       &OutboundProxy{},
		hostingEnabled: true,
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
	basePort := cmd.BasePort
	if basePort == 0 {
		basePort = DefaultBasePort
	}
	if _, err := AllowedPorts(basePort); err != nil {
		h.emitError(err)
		return
	}
	if err := os.MkdirAll(stateDir, 0o700); err != nil {
		h.emitError(fmt.Errorf("create state directory: %w", err))
		return
	}

	hostingEnabled := true
	if cmd.HostingEnabled != nil {
		hostingEnabled = *cmd.HostingEnabled
	}

	hostname := SanitizeHostname(cmd.Hostname)
	ctx, cancel := context.WithCancel(context.Background())
	wgPort := PickListenPort(DefaultWGPortStart, DefaultWGPortEnd)
	log.Printf("tsnet wireguard listen udp port=%d (preferred range %d-%d)", wgPort, DefaultWGPortStart, DefaultWGPortEnd)

	srv := &tsnet.Server{
		Dir:       stateDir,
		Hostname:  hostname,
		Port:      wgPort,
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
	h.outbound = &OutboundProxy{}
	h.basePort = basePort
	h.wgPort = wgPort
	h.hostname = hostname
	h.hostingEnabled = hostingEnabled
	h.lastAuth = ""
	h.lastPeersJSON = ""
	h.mu.Unlock()

	h.out.emit(Event{
		Type:           "status",
		Phase:          "starting",
		Hostname:       hostname,
		HostingEnabled: boolPtr(hostingEnabled),
		WGPort:         wgPort,
	})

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
	if h.server != tsnetNode(srv) {
		h.mu.Unlock()
		return
	}
	h.lc = lc
	h.watchWG.Add(2)
	h.mu.Unlock()

	go h.watchLoop(ctx, lc)
	go h.pollLoop(ctx, lc)
	h.refreshStatus()
}

func (h *helper) watchLoop(ctx context.Context, lc statusClient) {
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
}

func (h *helper) pollLoop(ctx context.Context, lc statusClient) {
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
	h.proxyMu.Lock()
	h.mu.Lock()
	ctx := h.ctx
	lc := h.lc
	proxy := h.proxy
	outbound := h.outbound
	hostingEnabled := h.hostingEnabled
	h.lastAuth = ""
	h.lastPeersJSON = ""
	h.mu.Unlock()

	if proxy != nil {
		_ = proxy.Close()
	}
	h.proxyMu.Unlock()

	if outbound != nil {
		wasActive := outbound.Active()
		_ = outbound.Close()
		if wasActive {
			h.out.emit(Event{Type: "target_cleared"})
		}
	}
	if lc == nil || ctx == nil {
		h.out.emit(Event{Type: "status", Phase: "stopped", HostingEnabled: boolPtr(hostingEnabled)})
		return
	}

	reqCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	if err := lc.Logout(reqCtx); err != nil {
		h.emitError(fmt.Errorf("logout: %w", err))
		return
	}
	emptyPeers := []PeerInfo{}
	h.out.emit(Event{Type: "peers", Peers: &emptyPeers})
	h.refreshStatus()
}

func (h *helper) setHosting(cmd Command) {
	enabledPtr := cmd.Enabled
	if enabledPtr == nil {
		enabledPtr = cmd.HostingEnabled
	}
	if enabledPtr == nil {
		h.emitError(errors.New("set_hosting requires enabled boolean"))
		return
	}
	if cmd.BasePort != 0 {
		if _, err := AllowedPorts(cmd.BasePort); err != nil {
			h.emitError(err)
			return
		}
	}

	h.proxyMu.Lock()
	h.mu.Lock()
	h.hostingEnabled = *enabledPtr
	if cmd.BasePort != 0 {
		h.basePort = cmd.BasePort
	}
	proxy := h.proxy
	hasClient := h.lc != nil && h.ctx != nil && h.server != nil
	hostingEnabled := h.hostingEnabled
	hostname := h.hostname
	h.mu.Unlock()

	if !hostingEnabled && proxy != nil {
		_ = proxy.Close()
	}
	h.proxyMu.Unlock()

	if hasClient {
		h.refreshStatus()
	} else {
		h.out.emit(Event{
			Type:           "status",
			Phase:          "stopped",
			Hostname:       hostname,
			HostingEnabled: boolPtr(hostingEnabled),
		})
	}
}

func (h *helper) refreshPeers(forceEmit bool) {
	h.mu.Lock()
	ctx := h.ctx
	lc := h.lc
	h.mu.Unlock()

	if lc == nil || ctx == nil {
		if forceEmit {
			empty := []PeerInfo{}
			h.out.emit(Event{Type: "peers", Peers: &empty})
		}
		return
	}

	reqCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	st, err := lc.Status(reqCtx)
	if err != nil || st == nil {
		if forceEmit && ctx.Err() == nil && err != nil {
			h.emitError(fmt.Errorf("query peers: %w", err))
		}
		return
	}

	h.emitPeersFromStatus(st, forceEmit)
}

func (h *helper) emitPeersFromStatus(st *ipnstate.Status, forceEmit bool) {
	peers := extractPeers(st)
	encoded, _ := json.Marshal(peers)
	serialized := string(encoded)

	h.mu.Lock()
	changed := serialized != h.lastPeersJSON
	if changed {
		h.lastPeersJSON = serialized
	}
	h.mu.Unlock()

	if forceEmit || changed {
		h.out.emit(Event{Type: "peers", Peers: &peers})
	}
}

func (h *helper) probeHost(cmd Command) {
	requestID := strings.TrimSpace(cmd.RequestID)
	h.mu.Lock()
	ctx := h.ctx
	srv := h.server
	if ctx == nil || srv == nil {
		h.mu.Unlock()
		h.out.emit(Event{
			Type:      "probe_result",
			RequestID: requestID,
			OK:        boolPtr(false),
			Error:     "remote access service is not running",
		})
		return
	}
	h.watchWG.Add(1)
	h.mu.Unlock()

	basePort := cmd.BasePort
	if basePort == 0 {
		basePort = DefaultBasePort
	}
	timeout := time.Duration(cmd.TimeoutMs) * time.Millisecond

	go func() {
		defer h.watchWG.Done()
		err := ProbeTCP(ctx, srv, cmd.TargetIP, basePort, timeout)
		if err != nil {
			h.out.emit(Event{
				Type:      "probe_result",
				RequestID: requestID,
				OK:        boolPtr(false),
				Error:     err.Error(),
			})
			return
		}
		h.out.emit(Event{
			Type:      "probe_result",
			RequestID: requestID,
			OK:        boolPtr(true),
		})
	}()
}

func (h *helper) selectTarget(cmd Command) {
	h.mu.Lock()
	ctx := h.ctx
	srv := h.server
	outbound := h.outbound
	h.mu.Unlock()

	if ctx == nil || srv == nil || outbound == nil {
		h.emitError(errors.New("remote access service is not running"))
		return
	}
	basePort := cmd.BasePort
	if basePort == 0 {
		basePort = DefaultBasePort
	}
	localPorts, err := outbound.SelectTarget(ctx, srv, cmd.TargetIP, basePort)
	if err != nil {
		h.emitError(err)
		return
	}
	if strings.TrimSpace(cmd.RIKeyHex) != "" {
		if err := outbound.SetRTSPKeyHex(cmd.RIKeyHex); err != nil {
			h.emitError(err)
			return
		}
	}
	targetIP := strings.TrimSpace(cmd.TargetIP)
	h.out.emit(Event{
		Type:       "target_ready",
		TargetIP:   targetIP,
		BasePort:   basePort,
		LocalPorts: &localPorts,
	})
}

func (h *helper) setTargetRTSPKey(cmd Command) {
	h.mu.Lock()
	ctx := h.ctx
	srv := h.server
	outbound := h.outbound
	h.mu.Unlock()

	if ctx == nil || srv == nil || outbound == nil {
		h.emitError(errors.New("remote access service is not running"))
		return
	}
	if err := outbound.SetRTSPKeyHex(cmd.RIKeyHex); err != nil {
		h.emitError(err)
		return
	}
	h.out.emit(Event{Type: "target_key_ready"})
}

func (h *helper) clearTarget() {
	h.mu.Lock()
	outbound := h.outbound
	h.mu.Unlock()

	if outbound != nil {
		_ = outbound.Close()
	}
	h.out.emit(Event{Type: "target_cleared"})
}

func (h *helper) refreshStatus() {
	h.mu.Lock()
	ctx := h.ctx
	srv := h.server
	lc := h.lc
	hostingEnabled := h.hostingEnabled
	h.mu.Unlock()

	if lc == nil || ctx == nil || srv == nil {
		h.out.emit(Event{Type: "status", Phase: "stopped", HostingEnabled: boolPtr(hostingEnabled)})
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

	h.proxyMu.Lock()
	h.mu.Lock()
	if h.ctx != ctx || h.server != srv || h.lc != lc {
		h.mu.Unlock()
		h.proxyMu.Unlock()
		return
	}
	proxy := h.proxy
	basePort := h.basePort
	wgPort := h.wgPort
	hostname := h.hostname
	hostingEnabled = h.hostingEnabled
	h.mu.Unlock()

	ev := statusToEvent(st, hostname, hostingEnabled)
	ev.WGPort = wgPort
	if ev.Phase == "running" && ev.IP != "" && hostingEnabled {
		if err := proxy.Start(ctx, srv, basePort, tailscaleBindIPs(st, ev.IP)); err != nil {
			h.emitError(err)
			ev.Phase = "error"
			ev.ConnectionMode = ""
			ev.DirectIPFamily = ""
			ev.Message = err.Error()
		}
	} else if proxy != nil {
		_ = proxy.Close()
	}
	h.proxyMu.Unlock()

	if st.AuthURL != "" && (ev.Phase == "needs_login" || ev.Phase == "needs_machine_auth") {
		h.emitAuthURL(st.AuthURL, false)
	}

	h.out.emit(ev)

	if ev.Phase == "running" {
		h.emitPeersFromStatus(st, false)
	}
}

func extractPeers(st *ipnstate.Status) []PeerInfo {
	peers := []PeerInfo{}
	if st == nil {
		return peers
	}
	for _, peer := range st.Peer {
		if peer == nil {
			continue
		}
		var ipStr string
		for _, ip := range peer.TailscaleIPs {
			if ip.IsValid() && ip.Is4() {
				ipStr = ip.String()
				break
			}
		}
		if ipStr == "" {
			for _, ip := range peer.TailscaleIPs {
				if ip.IsValid() && !ip.IsUnspecified() {
					ipStr = ip.String()
					break
				}
			}
		}
		if ipStr == "" {
			continue
		}

		connMode := ""
		directFamily := ""
		curAddr := strings.TrimSpace(peer.CurAddr)
		relay := strings.TrimSpace(peer.Relay)
		if peer.Active {
			if curAddr != "" {
				connMode = "direct"
				directFamily = DirectAddrIPFamily(curAddr)
			} else if relay != "" {
				connMode = "relay"
			}
		} else if relay != "" {
			connMode = "idle"
		}

		hostname := strings.TrimSpace(peer.HostName)
		dnsName := strings.TrimSuffix(strings.TrimSpace(peer.DNSName), ".")
		if hostname == "" && dnsName != "" {
			hostname = strings.Split(dnsName, ".")[0]
		}
		id := string(peer.ID)
		if id == "" {
			id = ipStr
		}
		peers = append(peers, PeerInfo{
			ID:              id,
			Hostname:        hostname,
			DNSName:         dnsName,
			IP:              ipStr,
			OS:              strings.TrimSpace(peer.OS),
			Online:          peer.Online,
			SideLanternHost: IsSideLanternHost(hostname),
			ConnectionMode:  connMode,
			DirectIPFamily:  directFamily,
			Relay:           relay,
		})
	}
	SortPeers(peers)
	return peers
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

func statusToEvent(st *ipnstate.Status, fallbackHostname string, hostingEnabled bool) Event {
	ev := Event{
		Type:           "status",
		Hostname:       fallbackHostname,
		HostingEnabled: boolPtr(hostingEnabled),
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

	if ev.Phase == "running" {
		hasDirect := false
		hasDirectIPv4 := false
		hasDirectIPv6 := false
		hasRelay := false
		for _, peer := range st.Peer {
			if peer == nil || !peer.Active {
				continue
			}
			if curAddr := strings.TrimSpace(peer.CurAddr); curAddr != "" {
				hasDirect = true
				switch DirectAddrIPFamily(curAddr) {
				case "ipv4":
					hasDirectIPv4 = true
				case "ipv6":
					hasDirectIPv6 = true
				}
			} else if strings.TrimSpace(peer.Relay) != "" {
				hasRelay = true
			}
		}
		switch {
		case hasDirect:
			ev.ConnectionMode = "direct"
			if hasDirectIPv6 {
				ev.DirectIPFamily = "ipv6"
			} else if hasDirectIPv4 {
				ev.DirectIPFamily = "ipv4"
			}
		case hasRelay:
			ev.ConnectionMode = "relay"
		default:
			ev.ConnectionMode = "idle"
		}
	}
	return ev
}

func (h *helper) stop() {
	h.proxyMu.Lock()
	h.mu.Lock()
	cancel := h.cancel
	srv := h.server
	proxy := h.proxy
	outbound := h.outbound
	hostingEnabled := h.hostingEnabled
	h.ctx = nil
	h.cancel = nil
	h.server = nil
	h.lc = nil
	h.wgPort = 0
	h.lastAuth = ""
	h.lastPeersJSON = ""
	h.mu.Unlock()

	if cancel != nil {
		cancel()
	}
	if proxy != nil {
		_ = proxy.Close()
	}
	h.proxyMu.Unlock()

	if outbound != nil {
		_ = outbound.Close()
	}
	if srv != nil {
		_ = srv.Close()
	}
	h.watchWG.Wait()
	h.out.emit(Event{Type: "status", Phase: "stopped", HostingEnabled: boolPtr(hostingEnabled)})
}

func (h *helper) handleCommand(cmd Command) bool {
	switch cmd.Type {
	case "start":
		h.start(cmd)
	case "set_hosting":
		h.setHosting(cmd)
	case "refresh_peers":
		h.refreshPeers(true)
	case "probe_host":
		h.probeHost(cmd)
	case "select_target":
		h.selectTarget(cmd)
	case "set_target_rtsp_key":
		h.setTargetRTSPKey(cmd)
	case "clear_target":
		h.clearTarget()
	case "login":
		h.login()
	case "logout":
		h.logout()
	case "status":
		h.refreshStatus()
	case "stop":
		h.stop()
		return true
	default:
		h.emitError(fmt.Errorf("unknown command %q", cmd.Type))
	}
	return false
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
		if h.handleCommand(cmd) {
			return
		}
	}
	h.stop()
}
