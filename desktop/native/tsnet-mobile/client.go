package tsnetmobile

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"tailscale.com/client/local"
	"tailscale.com/ipn"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/tsnet"
)

const (
	defaultProbeTimeout        = 3 * time.Second
	defaultResumeHealthTimeout = 3500 * time.Millisecond
	defaultResumeStartTimeout  = 15 * time.Second
	defaultResumePollInterval  = 150 * time.Millisecond
)

type ipnBusWatcher interface {
	Next() (ipn.Notify, error)
	Close() error
}

type tsnetBackend interface {
	Start() error
	Close() error
	Dial(ctx context.Context, network, address string) (net.Conn, error)
	Status(ctx context.Context) (*ipnstate.Status, error)
	StartLoginInteractive(ctx context.Context) error
	Logout(ctx context.Context) error
	WatchIPNBus(ctx context.Context, mask ipn.NotifyWatchOpt) (ipnBusWatcher, error)
	KickNetwork()
}

type realTsnetBackend struct {
	srv *tsnet.Server
	lc  *local.Client
}

func newRealTsnetBackend(stateDir, hostname string) tsnetBackend {
	ensureRuntimeEnv(stateDir)
	return &realTsnetBackend{
		srv: &tsnet.Server{
			Dir:       stateDir,
			Hostname:  hostname,
			Ephemeral: false,
			Logf:      func(string, ...any) {},
			UserLogf:  func(string, ...any) {},
		},
	}
}

func ensureRuntimeEnv(stateDir string) {
	if stateDir == "" {
		return
	}
	logsDir := filepath.Join(stateDir, "logs")
	cacheDir := filepath.Join(stateDir, "cache")
	_ = os.MkdirAll(logsDir, 0o700)
	_ = os.MkdirAll(cacheDir, 0o700)
	if os.Getenv("TS_LOGS_DIR") == "" {
		_ = os.Setenv("TS_LOGS_DIR", logsDir)
	}
	if os.Getenv("HOME") == "" {
		_ = os.Setenv("HOME", stateDir)
	}
	if os.Getenv("XDG_CONFIG_HOME") == "" {
		_ = os.Setenv("XDG_CONFIG_HOME", stateDir)
	}
	if os.Getenv("XDG_CACHE_HOME") == "" {
		_ = os.Setenv("XDG_CACHE_HOME", cacheDir)
	}
}

func (b *realTsnetBackend) Start() error {
	if err := b.srv.Start(); err != nil {
		return fmt.Errorf("start tsnet server: %w", err)
	}
	lc, err := b.srv.LocalClient()
	if err != nil {
		_ = b.srv.Close()
		return fmt.Errorf("create local client: %w", err)
	}
	b.lc = lc
	return nil
}

func (b *realTsnetBackend) Close() error {
	if b.srv == nil {
		return nil
	}
	return b.srv.Close()
}

func (b *realTsnetBackend) Dial(ctx context.Context, network, address string) (net.Conn, error) {
	return b.srv.Dial(ctx, network, address)
}

func (b *realTsnetBackend) Status(ctx context.Context) (*ipnstate.Status, error) {
	if b.lc == nil {
		return nil, errors.New("local client is not ready")
	}
	return b.lc.Status(ctx)
}

func (b *realTsnetBackend) StartLoginInteractive(ctx context.Context) error {
	if b.lc == nil {
		return errors.New("local client is not ready")
	}
	return b.lc.StartLoginInteractive(ctx)
}

func (b *realTsnetBackend) Logout(ctx context.Context) error {
	if b.lc == nil {
		return errors.New("local client is not ready")
	}
	return b.lc.Logout(ctx)
}

func (b *realTsnetBackend) WatchIPNBus(ctx context.Context, mask ipn.NotifyWatchOpt) (ipnBusWatcher, error) {
	if b.lc == nil {
		return nil, errors.New("local client is not ready")
	}
	return b.lc.WatchIPNBus(ctx, mask)
}

func (b *realTsnetBackend) KickNetwork() {
	if b.srv == nil {
		return
	}
	if sys := b.srv.Sys(); sys != nil {
		if nm, ok := sys.NetMon.GetOK(); ok && nm != nil {
			nm.InjectEvent()
		}
		if ms, ok := sys.MagicSock.GetOK(); ok && ms != nil {
			ms.SetNetworkUp(true)
			ms.Rebind()
			ms.ReSTUN("mobile-resume")
		}
	}
}

type resumeFlight struct {
	done chan struct{}
	err  error
}

// Client manages an embedded userspace Tailscale node and local GameStream loopback forwarder.
type Client struct {
	stateDir string
	hostname string
	listener EventListener

	backendFactory      func(stateDir, hostname string) tsnetBackend
	resumeHealthTimeout time.Duration
	resumeStartTimeout  time.Duration
	resumePollInterval  time.Duration

	mu           sync.Mutex
	ctx          context.Context
	cancel       context.CancelFunc
	backend      tsnetBackend
	proxy        *LoopbackProxy
	state        State
	lastJSON     string
	lifecycleGen uint64
	recovering   bool
	resumeFlight *resumeFlight
	watchWG      sync.WaitGroup
}

// NewClient creates a new embedded Tailscale mobile client storing state under stateDir.
func NewClient(stateDir string, hostname string, listener EventListener) (*Client, error) {
	cleanDir := strings.TrimSpace(stateDir)
	if cleanDir == "" {
		return nil, errors.New("stateDir is required")
	}
	cleanHost := SanitizeHostname(hostname)
	return &Client{
		stateDir:            cleanDir,
		hostname:            cleanHost,
		listener:            listener,
		backendFactory:      newRealTsnetBackend,
		resumeHealthTimeout: defaultResumeHealthTimeout,
		resumeStartTimeout:  defaultResumeStartTimeout,
		resumePollInterval:  defaultResumePollInterval,
		proxy:               &LoopbackProxy{},
		state: State{
			Phase:          "stopped",
			Hostname:       cleanHost,
			TargetBasePort: DefaultBasePort,
			Peers:          []Peer{},
		},
	}, nil
}

// Start launches the embedded tsnet node and begins watching Tailscale status and peers.
func (c *Client) Start() error {
	_ = c.Stop()

	if err := os.MkdirAll(c.stateDir, 0o700); err != nil {
		c.setError(fmt.Errorf("create state directory: %w", err))
		return err
	}

	ctx, cancel := context.WithCancel(context.Background())
	backend := c.newBackend()
	proxy := &LoopbackProxy{}

	c.mu.Lock()
	c.lifecycleGen++
	gen := c.lifecycleGen
	c.ctx = ctx
	c.cancel = cancel
	c.backend = backend
	c.proxy = proxy
	c.recovering = false
	c.state = State{
		Phase:          "starting",
		Hostname:       c.hostname,
		TargetBasePort: DefaultBasePort,
		Peers:          []Peer{},
	}
	c.mu.Unlock()
	c.notifyIfChanged(true)

	if err := backend.Start(); err != nil {
		c.abortFailedStart(gen, cancel, backend, proxy)
		c.setError(err)
		return err
	}

	c.mu.Lock()
	if c.backend != backend || c.lifecycleGen != gen {
		c.mu.Unlock()
		cancel()
		_ = backend.Close()
		return nil
	}
	c.mu.Unlock()

	c.watchWG.Add(2)
	go c.watchLoop(ctx, backend)
	go c.pollLoop(ctx, backend)
	_ = c.RefreshPeers()
	return nil
}

func (c *Client) newBackend() tsnetBackend {
	if c.backendFactory != nil {
		return c.backendFactory(c.stateDir, c.hostname)
	}
	return newRealTsnetBackend(c.stateDir, c.hostname)
}

func (c *Client) abortFailedStart(gen uint64, cancel context.CancelFunc, backend tsnetBackend, proxy *LoopbackProxy) {
	c.mu.Lock()
	if c.lifecycleGen == gen && c.backend == backend {
		c.ctx = nil
		c.cancel = nil
		c.backend = nil
		c.proxy = &LoopbackProxy{}
	}
	c.mu.Unlock()

	if cancel != nil {
		cancel()
	}
	if proxy != nil {
		_ = proxy.Close()
	}
	if backend != nil {
		_ = backend.Close()
	}
}

// Stop shuts down the loopback forwarder and embedded tsnet server.
func (c *Client) Stop() error {
	c.mu.Lock()
	c.lifecycleGen++
	c.recovering = false
	cancel := c.cancel
	backend := c.backend
	proxy := c.proxy
	c.ctx = nil
	c.cancel = nil
	c.backend = nil
	c.proxy = &LoopbackProxy{}
	c.mu.Unlock()

	if cancel != nil {
		cancel()
	}
	var errs []error
	if proxy != nil {
		if err := proxy.Close(); err != nil {
			errs = append(errs, err)
		}
	}
	if backend != nil {
		if err := backend.Close(); err != nil {
			errs = append(errs, err)
		}
	}
	c.watchWG.Wait()

	c.mu.Lock()
	c.state = State{
		Phase:          "stopped",
		Hostname:       c.hostname,
		TargetBasePort: DefaultBasePort,
		Peers:          []Peer{},
	}
	c.mu.Unlock()
	c.notifyIfChanged(false)
	return errors.Join(errs...)
}

// MarkStale marks the active loopback proxy as stale so the next SetTarget or Resume
// closes and recreates all 127.0.0.1 listeners (e.g. when entering background).
func (c *Client) MarkStale() {
	c.mu.Lock()
	proxy := c.proxy
	c.mu.Unlock()
	if proxy != nil {
		proxy.MarkStale()
	}
}

// Resume performs foreground/network-change self-healing:
// Step A: kicks NetMon/MagicSock and forces a LoopbackProxy rebuild for the active target.
// Step B: verifies Tailscale is Running and probes the active target over tsnet.
// Step C: falls back to a full backend restart while preserving TargetIP and TargetBasePort.
func (c *Client) Resume() error {
	c.mu.Lock()
	if c.resumeFlight != nil {
		flight := c.resumeFlight
		c.mu.Unlock()
		<-flight.done
		return flight.err
	}
	if c.backend == nil && c.state.Phase != "error" {
		c.mu.Unlock()
		return errors.New("tailscale client is not started")
	}

	flight := &resumeFlight{done: make(chan struct{})}
	c.resumeFlight = flight
	startGen := c.lifecycleGen
	savedTargetIP := c.state.TargetIP
	savedBasePort := c.state.TargetBasePort
	if savedBasePort == 0 {
		savedBasePort = DefaultBasePort
	}
	ctx := c.ctx
	backend := c.backend
	proxy := c.proxy
	c.recovering = true
	c.state.Phase = "recovering"
	c.state.Error = ""
	c.mu.Unlock()

	c.notifyIfChanged(true)

	err := c.runResume(startGen, ctx, backend, proxy, savedTargetIP, savedBasePort)

	c.mu.Lock()
	flight.err = err
	if c.resumeFlight == flight {
		c.resumeFlight = nil
	}
	c.mu.Unlock()
	close(flight.done)
	return err
}

func (c *Client) isSuperseded(startGen uint64) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.lifecycleGen != startGen
}

func (c *Client) finishResumeWithError(startGen uint64, savedTargetIP string, savedBasePort int, err error) error {
	c.mu.Lock()
	if c.lifecycleGen != startGen {
		c.mu.Unlock()
		return errors.New("tailscale client stopped during resume")
	}
	c.recovering = false
	c.state.Phase = "error"
	c.state.Error = err.Error()
	c.state.TargetIP = savedTargetIP
	c.state.TargetBasePort = savedBasePort
	c.mu.Unlock()
	c.notifyIfChanged(true)
	return err
}

func (c *Client) runResume(
	startGen uint64,
	ctx context.Context,
	backend tsnetBackend,
	proxy *LoopbackProxy,
	savedTargetIP string,
	savedBasePort int,
) error {
	healthTimeout := c.resumeHealthTimeout
	if healthTimeout <= 0 {
		healthTimeout = defaultResumeHealthTimeout
	}

	// Step A + B: Light recovery (network kick + forced loopback rebuild + health check).
	if ctx != nil && backend != nil && proxy != nil {
		backend.KickNetwork()

		var lightErr error
		if savedTargetIP != "" {
			if err := proxy.RebuildTarget(ctx, backend, savedTargetIP, savedBasePort); err != nil {
				lightErr = fmt.Errorf("rebuild loopback proxy: %w", err)
			}
		}

		var st *ipnstate.Status
		if lightErr == nil {
			reqCtx, cancel := context.WithTimeout(ctx, healthTimeout)
			var err error
			st, err = backend.Status(reqCtx)
			cancel()
			if err != nil {
				lightErr = fmt.Errorf("resume health status: %w", err)
			} else if st == nil {
				lightErr = errors.New("resume health status returned nil")
			} else if st.BackendState == "NeedsLogin" || st.BackendState == "NeedsMachineAuth" {
				if c.isSuperseded(startGen) {
					return errors.New("tailscale client stopped during resume")
				}
				c.mu.Lock()
				c.recovering = false
				c.state.TargetIP = savedTargetIP
				c.state.TargetBasePort = savedBasePort
				c.mu.Unlock()
				c.applyStatus(st, ValidateAuthURL(st.AuthURL))
				return nil
			} else if st.BackendState != "Running" {
				lightErr = fmt.Errorf("tailscale backend state %q is not running", st.BackendState)
			} else if st.Self != nil && !st.Self.Online {
				lightErr = errors.New("local tailscale node is offline")
			}
		}

		if lightErr == nil && savedTargetIP != "" && !isPeerExplicitlyOffline(st, savedTargetIP) {
			if err := probeTargetTCP(ctx, backend, savedTargetIP, savedBasePort, healthTimeout); err != nil {
				lightErr = fmt.Errorf("resume target probe: %w", err)
			}
		}

		if lightErr == nil {
			if c.isSuperseded(startGen) {
				return errors.New("tailscale client stopped during resume")
			}
			c.mu.Lock()
			c.recovering = false
			c.state.TargetIP = savedTargetIP
			c.state.TargetBasePort = savedBasePort
			c.mu.Unlock()
			c.applyStatus(st, ValidateAuthURL(st.AuthURL))
			return nil
		}
	}

	// Step C: Fallback full restart (Stop runtime -> Start runtime -> SetTarget).
	if c.isSuperseded(startGen) {
		return errors.New("tailscale client stopped during resume")
	}

	c.stopRuntimeForResume(startGen)

	if c.isSuperseded(startGen) {
		return errors.New("tailscale client stopped during resume")
	}

	if err := os.MkdirAll(c.stateDir, 0o700); err != nil {
		return c.finishResumeWithError(startGen, savedTargetIP, savedBasePort, fmt.Errorf("create state directory: %w", err))
	}

	newCtx, newCancel := context.WithCancel(context.Background())
	newBackend := c.newBackend()
	newProxy := &LoopbackProxy{}

	c.mu.Lock()
	if c.lifecycleGen != startGen {
		c.mu.Unlock()
		newCancel()
		return errors.New("tailscale client stopped during resume")
	}
	c.ctx = newCtx
	c.cancel = newCancel
	c.backend = newBackend
	c.proxy = newProxy
	c.mu.Unlock()

	if err := newBackend.Start(); err != nil {
		c.abortFailedStart(startGen, newCancel, newBackend, newProxy)
		return c.finishResumeWithError(startGen, savedTargetIP, savedBasePort, err)
	}

	if c.isSuperseded(startGen) {
		newCancel()
		_ = newProxy.Close()
		_ = newBackend.Close()
		return errors.New("tailscale client stopped during resume")
	}

	c.watchWG.Add(2)
	go c.watchLoop(newCtx, newBackend)
	go c.pollLoop(newCtx, newBackend)

	st, err := c.waitForReadyStatus(newCtx, newBackend, c.resumeStartTimeout)
	if err != nil {
		return c.finishResumeWithError(startGen, savedTargetIP, savedBasePort, err)
	}

	if c.isSuperseded(startGen) {
		return errors.New("tailscale client stopped during resume")
	}

	if st.BackendState == "NeedsLogin" || st.BackendState == "NeedsMachineAuth" {
		c.mu.Lock()
		c.recovering = false
		c.state.TargetIP = savedTargetIP
		c.state.TargetBasePort = savedBasePort
		c.mu.Unlock()
		c.applyStatus(st, ValidateAuthURL(st.AuthURL))
		return nil
	}

	if savedTargetIP != "" {
		if err := newProxy.RebuildTarget(newCtx, newBackend, savedTargetIP, savedBasePort); err != nil {
			return c.finishResumeWithError(startGen, savedTargetIP, savedBasePort, fmt.Errorf("restore target after restart: %w", err))
		}
	}

	if c.isSuperseded(startGen) {
		return errors.New("tailscale client stopped during resume")
	}

	c.mu.Lock()
	c.recovering = false
	c.state.TargetIP = savedTargetIP
	c.state.TargetBasePort = savedBasePort
	c.mu.Unlock()
	c.applyStatus(st, ValidateAuthURL(st.AuthURL))
	return nil
}

func (c *Client) stopRuntimeForResume(startGen uint64) {
	c.mu.Lock()
	if c.lifecycleGen != startGen {
		c.mu.Unlock()
		return
	}
	cancel := c.cancel
	backend := c.backend
	proxy := c.proxy
	c.ctx = nil
	c.cancel = nil
	c.backend = nil
	c.proxy = &LoopbackProxy{}
	c.mu.Unlock()

	if cancel != nil {
		cancel()
	}
	if proxy != nil {
		_ = proxy.Close()
	}
	if backend != nil {
		_ = backend.Close()
	}
	c.watchWG.Wait()
}

func isPeerExplicitlyOffline(st *ipnstate.Status, targetIP string) bool {
	if st == nil || targetIP == "" {
		return false
	}
	for _, p := range st.Peer {
		if p == nil {
			continue
		}
		for _, ip := range p.TailscaleIPs {
			if ip.Is4() && ip.String() == targetIP {
				return !p.Online
			}
		}
	}
	return false
}

func (c *Client) waitForReadyStatus(ctx context.Context, backend tsnetBackend, timeout time.Duration) (*ipnstate.Status, error) {
	if timeout <= 0 {
		timeout = defaultResumeStartTimeout
	}
	pollInterval := c.resumePollInterval
	if pollInterval <= 0 {
		pollInterval = defaultResumePollInterval
	}
	healthTimeout := c.resumeHealthTimeout
	if healthTimeout <= 0 {
		healthTimeout = defaultResumeHealthTimeout
	}

	deadline := time.Now().Add(timeout)
	var lastErr error
	for {
		remaining := time.Until(deadline)
		if remaining <= 0 {
			if lastErr != nil {
				return nil, fmt.Errorf("wait for tailscale running: %w", lastErr)
			}
			return nil, errors.New("timed out waiting for tailscale to reach Running state")
		}
		perCall := remaining
		if perCall > healthTimeout {
			perCall = healthTimeout
		}
		reqCtx, cancel := context.WithTimeout(ctx, perCall)
		st, err := backend.Status(reqCtx)
		cancel()
		if err == nil && st != nil {
			switch st.BackendState {
			case "Running", "NeedsLogin", "NeedsMachineAuth":
				return st, nil
			default:
				lastErr = fmt.Errorf("backend state %q", st.BackendState)
			}
		} else if err != nil {
			lastErr = err
		}

		wait := pollInterval
		if rem := time.Until(deadline); rem < wait {
			wait = rem
		}
		if wait <= 0 {
			continue
		}
		timer := time.NewTimer(wait)
		select {
		case <-ctx.Done():
			timer.Stop()
			return nil, ctx.Err()
		case <-timer.C:
		}
	}
}

// ProbeHost performs a direct TCP reachability probe over tsnet to targetIP:basePort
// without touching or disrupting the active 127.0.0.1 loopback forwarder.
func (c *Client) ProbeHost(targetIP string, basePort int, timeoutMs int) error {
	cleanIP := strings.TrimSpace(targetIP)
	parsed, err := netip.ParseAddr(cleanIP)
	if err != nil || !parsed.IsValid() || !parsed.Is4() {
		return fmt.Errorf("invalid target IPv4 address %q", targetIP)
	}
	if basePort == 0 {
		basePort = DefaultBasePort
	}
	if _, err := AllowedPorts(basePort); err != nil {
		return err
	}
	timeout := defaultProbeTimeout
	if timeoutMs > 0 {
		timeout = time.Duration(timeoutMs) * time.Millisecond
	}

	c.mu.Lock()
	ctx := c.ctx
	backend := c.backend
	c.mu.Unlock()

	if ctx == nil || backend == nil {
		return errors.New("tailscale client is not started")
	}
	return probeTargetTCP(ctx, backend, parsed.String(), basePort, timeout)
}

func probeTargetTCP(ctx context.Context, dialer Dialer, targetIP string, basePort int, timeout time.Duration) error {
	if timeout <= 0 {
		timeout = defaultProbeTimeout
	}
	dialCtx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	addr := net.JoinHostPort(targetIP, strconv.Itoa(basePort))
	conn, err := dialer.Dial(dialCtx, "tcp4", addr)
	if err != nil {
		return fmt.Errorf("probe %s: %w", addr, err)
	}
	_ = conn.Close()
	return nil
}

// Login triggers an interactive Tailscale login and publishes the validated authUrl in state.
func (c *Client) Login() error {
	c.mu.Lock()
	ctx := c.ctx
	backend := c.backend
	c.mu.Unlock()

	if backend == nil || ctx == nil {
		return errors.New("tailscale client is not started")
	}

	reqCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	if err := backend.StartLoginInteractive(reqCtx); err != nil {
		c.setError(fmt.Errorf("start login: %w", err))
		return err
	}
	if st, err := backend.Status(reqCtx); err == nil && st != nil {
		c.applyStatus(st, ValidateAuthURL(st.AuthURL))
	}
	return nil
}

// Logout signs out of Tailscale and stops any active loopback forwarding.
func (c *Client) Logout() error {
	c.mu.Lock()
	ctx := c.ctx
	backend := c.backend
	proxy := c.proxy
	c.mu.Unlock()

	if proxy != nil {
		_ = proxy.Close()
	}
	if backend == nil || ctx == nil {
		return nil
	}

	reqCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	if err := backend.Logout(reqCtx); err != nil {
		c.setError(fmt.Errorf("logout: %w", err))
		return err
	}

	c.mu.Lock()
	c.state.TargetIP = ""
	c.state.TargetBasePort = DefaultBasePort
	c.state.ConnectionMode = ""
	c.state.DirectIPFamily = ""
	c.state.Relay = ""
	c.state.AuthURL = ""
	c.state.Peers = []Peer{}
	c.mu.Unlock()
	_ = c.RefreshPeers()
	return nil
}

// RefreshPeers queries the current Tailscale status and online peers, emitting updated state JSON.
func (c *Client) RefreshPeers() error {
	c.mu.Lock()
	ctx := c.ctx
	backend := c.backend
	c.mu.Unlock()

	if backend == nil || ctx == nil {
		return errors.New("tailscale client is not started")
	}

	reqCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	st, err := backend.Status(reqCtx)
	if err != nil {
		if ctx.Err() == nil && !c.isRecovering() {
			c.setError(fmt.Errorf("query status: %w", err))
		}
		return err
	}
	if st != nil {
		c.applyStatus(st, ValidateAuthURL(st.AuthURL))
	}
	return nil
}

func (c *Client) isRecovering() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.recovering
}

// GetStateJSON returns the latest serialized State JSON snapshot.
func (c *Client) GetStateJSON() string {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.state.MarshalJSONString()
}

// SetTarget starts or retargets the 127.0.0.1 loopback forwarder to targetIP.
// Passing an empty targetIP stops forwarding without stopping Tailscale.
func (c *Client) SetTarget(targetIP string, basePort int) error {
	c.mu.Lock()
	ctx := c.ctx
	backend := c.backend
	proxy := c.proxy
	c.mu.Unlock()

	if basePort == 0 {
		basePort = DefaultBasePort
	}
	cleanIP := strings.TrimSpace(targetIP)
	if cleanIP == "" {
		if proxy != nil {
			_ = proxy.Close()
		}
		c.mu.Lock()
		c.state.TargetIP = ""
		c.state.TargetBasePort = basePort
		c.state.ConnectionMode = ""
		c.state.DirectIPFamily = ""
		c.state.Relay = ""
		c.mu.Unlock()
		c.notifyIfChanged(false)
		return nil
	}

	parsed, err := netip.ParseAddr(cleanIP)
	if err != nil || !parsed.IsValid() || !parsed.Is4() {
		return fmt.Errorf("invalid target IPv4 address %q", targetIP)
	}
	canonicalIP := parsed.String()

	if ctx == nil || backend == nil || proxy == nil {
		return errors.New("tailscale client is not started")
	}
	if err := proxy.SetTarget(ctx, backend, canonicalIP, basePort); err != nil {
		return err
	}

	c.mu.Lock()
	c.state.TargetIP = canonicalIP
	c.state.TargetBasePort = basePort
	applyTargetConnectionMode(&c.state)
	c.mu.Unlock()
	c.notifyIfChanged(false)
	return nil
}

func (c *Client) watchLoop(ctx context.Context, backend tsnetBackend) {
	defer c.watchWG.Done()
	for ctx.Err() == nil {
		watcher, err := backend.WatchIPNBus(ctx, ipn.NotifyInitialState|ipn.NotifyInitialStatus)
		if err != nil {
			if ctx.Err() != nil {
				return
			}
			select {
			case <-ctx.Done():
				return
			case <-time.After(500 * time.Millisecond):
			}
			continue
		}
		for {
			n, err := watcher.Next()
			if err != nil {
				_ = watcher.Close()
				break
			}
			if n.ErrMessage != nil && *n.ErrMessage != "" && !c.isRecovering() {
				c.setError(errors.New(*n.ErrMessage))
			}
			var authURL string
			if n.BrowseToURL != nil && *n.BrowseToURL != "" {
				authURL = ValidateAuthURL(*n.BrowseToURL)
				if authURL != "" {
					c.mu.Lock()
					c.state.AuthURL = authURL
					c.mu.Unlock()
				}
			}
			if n.State != nil || n.LoginFinished != nil || n.BrowseToURL != nil {
				_ = c.RefreshPeers()
			}
		}
	}
}

func (c *Client) pollLoop(ctx context.Context, backend tsnetBackend) {
	defer c.watchWG.Done()
	ticker := time.NewTicker(10 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			if backend != nil {
				_ = c.RefreshPeers()
			}
		}
	}
}

func (c *Client) applyStatus(st *ipnstate.Status, authURL string) {
	next := statusToState(st, c.hostname)

	c.mu.Lock()
	if c.recovering {
		next.Phase = "recovering"
		next.Error = ""
	}
	next.TargetIP = c.state.TargetIP
	next.TargetBasePort = c.state.TargetBasePort
	if next.TargetBasePort == 0 {
		next.TargetBasePort = DefaultBasePort
	}
	if authURL != "" {
		next.AuthURL = authURL
	} else if (next.Phase == "needs_login" || next.Phase == "needs_machine_auth") && c.state.AuthURL != "" {
		next.AuthURL = c.state.AuthURL
	}
	applyTargetConnectionMode(&next)
	c.state = next
	c.mu.Unlock()

	c.notifyIfChanged(false)
}

func peerConnectionMode(curAddr, relay string) (string, string) {
	cleanCurAddr := strings.TrimSpace(curAddr)
	cleanRelay := strings.TrimSpace(relay)
	if cleanCurAddr != "" {
		return "direct", cleanRelay
	}
	if cleanRelay != "" {
		return "relay", cleanRelay
	}
	return "idle", ""
}

func applyTargetConnectionMode(s *State) {
	s.ConnectionMode = ""
	s.DirectIPFamily = ""
	s.Relay = ""
	if s.TargetIP == "" {
		return
	}
	for _, p := range s.Peers {
		if p.IP != s.TargetIP {
			continue
		}
		if p.ConnectionMode == "direct" {
			s.ConnectionMode = "direct"
			s.DirectIPFamily = p.DirectIPFamily
			s.Relay = ""
		} else if p.ConnectionMode == "relay" {
			s.ConnectionMode = "relay"
			s.Relay = p.Relay
		}
		return
	}
}

func statusToState(st *ipnstate.Status, fallbackHostname string) State {
	out := State{
		Phase:          "stopped",
		Hostname:       fallbackHostname,
		TargetBasePort: DefaultBasePort,
		Peers:          []Peer{},
	}
	if st == nil {
		return out
	}

	switch st.BackendState {
	case "Running":
		out.Phase = "running"
	case "NeedsLogin":
		out.Phase = "needs_login"
	case "NeedsMachineAuth":
		out.Phase = "needs_machine_auth"
	case "Starting", "NoState":
		out.Phase = "starting"
	default:
		out.Phase = "stopped"
	}

	if out.Phase == "needs_login" || out.Phase == "needs_machine_auth" {
		out.AuthURL = ValidateAuthURL(st.AuthURL)
	}

	for _, ip := range st.TailscaleIPs {
		if ip.Is4() {
			out.IP = ip.String()
			break
		}
	}
	if st.Self != nil {
		if st.Self.HostName != "" {
			out.Hostname = st.Self.HostName
		}
		if st.Self.DNSName != "" {
			out.DNSName = strings.TrimSuffix(st.Self.DNSName, ".")
		}
		if out.IP == "" {
			for _, ip := range st.Self.TailscaleIPs {
				if ip.Is4() {
					out.IP = ip.String()
					break
				}
			}
		}
	}

	peers := make([]Peer, 0, len(st.Peer))
	for _, p := range st.Peer {
		if p == nil {
			continue
		}
		var peerIP string
		for _, ip := range p.TailscaleIPs {
			if ip.Is4() {
				peerIP = ip.String()
				break
			}
		}
		if peerIP == "" {
			continue
		}
		hostname := strings.TrimSpace(p.HostName)
		dnsName := strings.TrimSuffix(strings.TrimSpace(p.DNSName), ".")
		if hostname == "" && dnsName != "" {
			hostname = strings.Split(dnsName, ".")[0]
		}
		mode, relayCode := peerConnectionMode(p.CurAddr, p.Relay)
		directFamily := ""
		if mode == "direct" {
			directFamily = DirectAddrIPFamily(p.CurAddr)
		}
		peers = append(peers, Peer{
			ID:             string(p.ID),
			Hostname:       hostname,
			DNSName:        dnsName,
			IP:             peerIP,
			OS:             p.OS,
			Online:         p.Online,
			IsSideLantern:  IsSideLanternHostname(hostname),
			ConnectionMode: mode,
			DirectIPFamily: directFamily,
			Relay:          relayCode,
		})
	}
	SortPeers(peers)
	out.Peers = peers
	return out
}

func (c *Client) setError(err error) {
	if err == nil {
		return
	}
	c.mu.Lock()
	c.state.Phase = "error"
	c.state.Error = err.Error()
	c.mu.Unlock()
	c.notifyIfChanged(true)
}

func (c *Client) notifyIfChanged(force bool) {
	c.mu.Lock()
	payload := c.state.MarshalJSONString()
	changed := force || payload != c.lastJSON
	if changed {
		c.lastJSON = payload
	}
	listener := c.listener
	c.mu.Unlock()

	if changed && listener != nil {
		listener.OnStateChanged(payload)
	}
}
