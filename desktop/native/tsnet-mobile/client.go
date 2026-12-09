package tsnetmobile

import (
	"context"
	"errors"
	"fmt"
	"os"
	"strings"
	"sync"
	"time"

	"tailscale.com/client/local"
	"tailscale.com/ipn"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/tsnet"
)

// Client manages an embedded userspace Tailscale node and local GameStream loopback forwarder.
type Client struct {
	stateDir string
	hostname string
	listener EventListener

	mu       sync.Mutex
	ctx      context.Context
	cancel   context.CancelFunc
	server   *tsnet.Server
	lc       *local.Client
	proxy    *LoopbackProxy
	state    State
	lastJSON string
	watchWG  sync.WaitGroup
}

// NewClient creates a new embedded Tailscale mobile client storing state under stateDir.
func NewClient(stateDir string, hostname string, listener EventListener) (*Client, error) {
	cleanDir := strings.TrimSpace(stateDir)
	if cleanDir == "" {
		return nil, errors.New("stateDir is required")
	}
	cleanHost := SanitizeHostname(hostname)
	return &Client{
		stateDir: cleanDir,
		hostname: cleanHost,
		listener: listener,
		proxy:    &LoopbackProxy{},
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
	srv := &tsnet.Server{
		Dir:       c.stateDir,
		Hostname:  c.hostname,
		Ephemeral: false,
		Logf:      func(string, ...any) {},
		UserLogf:  func(string, ...any) {},
	}

	c.mu.Lock()
	c.ctx = ctx
	c.cancel = cancel
	c.server = srv
	c.proxy = &LoopbackProxy{}
	c.state = State{
		Phase:          "starting",
		Hostname:       c.hostname,
		TargetBasePort: DefaultBasePort,
		Peers:          []Peer{},
	}
	c.mu.Unlock()
	c.notifyIfChanged(true)

	if err := srv.Start(); err != nil {
		c.setError(fmt.Errorf("start tsnet server: %w", err))
		_ = c.Stop()
		return err
	}

	lc, err := srv.LocalClient()
	if err != nil {
		c.setError(fmt.Errorf("create local client: %w", err))
		_ = c.Stop()
		return err
	}

	c.mu.Lock()
	if c.server != srv {
		c.mu.Unlock()
		return nil
	}
	c.lc = lc
	c.mu.Unlock()

	c.watchWG.Add(2)
	go c.watchLoop(ctx, lc)
	go c.pollLoop(ctx, lc)
	_ = c.RefreshPeers()
	return nil
}

// Stop shuts down the loopback forwarder and embedded tsnet server.
func (c *Client) Stop() error {
	c.mu.Lock()
	cancel := c.cancel
	srv := c.server
	proxy := c.proxy
	c.ctx = nil
	c.cancel = nil
	c.server = nil
	c.lc = nil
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
	if srv != nil {
		if err := srv.Close(); err != nil {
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

// Login triggers an interactive Tailscale login and publishes the validated authUrl in state.
func (c *Client) Login() error {
	c.mu.Lock()
	ctx := c.ctx
	lc := c.lc
	c.mu.Unlock()

	if lc == nil || ctx == nil {
		return errors.New("tailscale client is not started")
	}

	reqCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	if err := lc.StartLoginInteractive(reqCtx); err != nil {
		c.setError(fmt.Errorf("start login: %w", err))
		return err
	}
	if st, err := lc.Status(reqCtx); err == nil && st != nil {
		c.applyStatus(st, ValidateAuthURL(st.AuthURL))
	}
	return nil
}

// Logout signs out of Tailscale and stops any active loopback forwarding.
func (c *Client) Logout() error {
	c.mu.Lock()
	ctx := c.ctx
	lc := c.lc
	proxy := c.proxy
	c.mu.Unlock()

	if proxy != nil {
		_ = proxy.Close()
	}
	if lc == nil || ctx == nil {
		return nil
	}

	reqCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	if err := lc.Logout(reqCtx); err != nil {
		c.setError(fmt.Errorf("logout: %w", err))
		return err
	}

	c.mu.Lock()
	c.state.TargetIP = ""
	c.state.TargetBasePort = DefaultBasePort
	c.state.ConnectionMode = ""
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
	lc := c.lc
	c.mu.Unlock()

	if lc == nil || ctx == nil {
		return errors.New("tailscale client is not started")
	}

	reqCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	st, err := lc.Status(reqCtx)
	if err != nil {
		if ctx.Err() == nil {
			c.setError(fmt.Errorf("query status: %w", err))
		}
		return err
	}
	if st != nil {
		c.applyStatus(st, ValidateAuthURL(st.AuthURL))
	}
	return nil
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
	srv := c.server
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
		c.state.Relay = ""
		c.mu.Unlock()
		c.notifyIfChanged(false)
		return nil
	}

	if ctx == nil || srv == nil || proxy == nil {
		return errors.New("tailscale client is not started")
	}
	if err := proxy.SetTarget(ctx, srv, cleanIP, basePort); err != nil {
		return err
	}

	c.mu.Lock()
	c.state.TargetIP = cleanIP
	c.state.TargetBasePort = basePort
	applyTargetConnectionMode(&c.state)
	c.mu.Unlock()
	c.notifyIfChanged(false)
	return nil
}

func (c *Client) watchLoop(ctx context.Context, lc *local.Client) {
	defer c.watchWG.Done()
	for ctx.Err() == nil {
		watcher, err := lc.WatchIPNBus(ctx, ipn.NotifyInitialState|ipn.NotifyInitialStatus)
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
			if n.ErrMessage != nil && *n.ErrMessage != "" {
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

func (c *Client) pollLoop(ctx context.Context, lc *local.Client) {
	defer c.watchWG.Done()
	ticker := time.NewTicker(10 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			if lc != nil {
				_ = c.RefreshPeers()
			}
		}
	}
}

func (c *Client) applyStatus(st *ipnstate.Status, authURL string) {
	next := statusToState(st, c.hostname)

	c.mu.Lock()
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
		peers = append(peers, Peer{
			ID:             string(p.ID),
			Hostname:       hostname,
			DNSName:        dnsName,
			IP:             peerIP,
			OS:             p.OS,
			Online:         p.Online,
			IsSideLantern:  IsSideLanternHostname(hostname),
			ConnectionMode: mode,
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
