package tsnetmobile

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/netip"
	"strings"
	"sync"
	"testing"
	"time"

	"tailscale.com/ipn/ipnstate"
	"tailscale.com/tailcfg"
	"tailscale.com/types/key"
)

type mockDialer struct {
	mu      sync.Mutex
	tcpAddr string
	udpAddr string
	dials   []string
}

func (m *mockDialer) Dial(ctx context.Context, network, address string) (net.Conn, error) {
	m.mu.Lock()
	m.dials = append(m.dials, network+":"+address)
	tcpAddr := m.tcpAddr
	udpAddr := m.udpAddr
	m.mu.Unlock()

	var d net.Dialer
	if strings.HasPrefix(network, "tcp") {
		return d.DialContext(ctx, "tcp4", tcpAddr)
	}
	return d.DialContext(ctx, "udp4", udpAddr)
}

func (m *mockDialer) recordedDials() []string {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := make([]string, len(m.dials))
	copy(out, m.dials)
	return out
}

func TestValidateAuthURL(t *testing.T) {
	valid := []string{
		"https://login.tailscale.com/a/123456",
		"https://tailscale.com/login",
		"  https://controlplane.tailscale.com/auth?foo=bar  ",
	}
	for _, raw := range valid {
		if got := ValidateAuthURL(raw); got == "" {
			t.Fatalf("expected valid auth URL for %q, got empty", raw)
		}
	}

	invalid := []string{
		"",
		"http://login.tailscale.com/a/123",
		"https://evil-tailscale.com/a/123",
		"https://tailscale.com.evil.example/a/123",
		"javascript:alert(1)",
		"not a url",
	}
	for _, raw := range invalid {
		if got := ValidateAuthURL(raw); got != "" {
			t.Fatalf("expected empty for invalid auth URL %q, got %q", raw, got)
		}
	}
}

func TestSortPeersAndSideLanternDetection(t *testing.T) {
	peers := []Peer{
		{ID: "4", Hostname: "zeta-box", Online: true, IsSideLantern: IsSideLanternHostname("zeta-box")},
		{ID: "3", Hostname: "beta-sl-server", Online: false, IsSideLantern: IsSideLanternHostname("beta-sl-server")},
		{ID: "2", Hostname: "alpha-sl-server", Online: true, IsSideLantern: IsSideLanternHostname("alpha-sl-server")},
		{ID: "1", Hostname: "mac-SL-SERVER", Online: true, IsSideLantern: IsSideLanternHostname("mac-SL-SERVER")},
		{ID: "5", Hostname: "offline-laptop", Online: false, IsSideLantern: IsSideLanternHostname("offline-laptop")},
	}

	if !peers[1].IsSideLantern || !peers[2].IsSideLantern || !peers[3].IsSideLantern {
		t.Fatalf("expected *-sl-server hostnames to be flagged as SideLantern")
	}
	if peers[0].IsSideLantern || peers[4].IsSideLantern {
		t.Fatalf("expected non-SideLantern hostnames not to be flagged")
	}

	SortPeers(peers)
	wantOrder := []string{"alpha-sl-server", "mac-SL-SERVER", "beta-sl-server", "zeta-box", "offline-laptop"}
	for i, want := range wantOrder {
		if peers[i].Hostname != want {
			t.Fatalf("peer[%d] = %q, want %q (full: %+v)", i, peers[i].Hostname, want, peers)
		}
	}
}

func TestStateJSONSchema(t *testing.T) {
	s := State{
		Phase:          "stopped",
		Hostname:       "iphone-client",
		TargetBasePort: DefaultBasePort,
	}
	raw := s.MarshalJSONString()
	var decoded map[string]any
	if err := json.Unmarshal([]byte(raw), &decoded); err != nil {
		t.Fatalf("invalid JSON: %v", err)
	}
	for _, key := range []string{"phase", "ip", "dnsName", "hostname", "authUrl", "targetIp", "targetBasePort", "connectionMode", "relay", "error", "peers"} {
		if _, ok := decoded[key]; !ok {
			t.Fatalf("missing key %q in state JSON: %s", key, raw)
		}
	}
	peersVal, ok := decoded["peers"].([]any)
	if !ok || len(peersVal) != 0 {
		t.Fatalf("expected empty JSON array for peers, got %#v", decoded["peers"])
	}
}

func TestLoopbackTCPForwarder(t *testing.T) {
	echoLn, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen echo: %v", err)
	}
	defer echoLn.Close()
	go func() {
		for {
			c, err := echoLn.Accept()
			if err != nil {
				return
			}
			go func(conn net.Conn) {
				defer conn.Close()
				_, _ = io.Copy(conn, conn)
			}(c)
		}
	}()

	localLn, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen local: %v", err)
	}
	dialer := &mockDialer{tcpAddr: echoLn.Addr().String()}
	fwd := NewLoopbackTCPForwarder(context.Background(), localLn, dialer, "100.64.0.10:47989")
	defer fwd.Close()

	conn, err := net.DialTimeout("tcp4", fwd.Addr().String(), 2*time.Second)
	if err != nil {
		t.Fatalf("dial forwarder: %v", err)
	}
	defer conn.Close()

	payload := []byte("hello-sidelantern-tcp")
	if _, err := conn.Write(payload); err != nil {
		t.Fatalf("write: %v", err)
	}
	_ = conn.(*net.TCPConn).CloseWrite()

	got, err := io.ReadAll(conn)
	if err != nil {
		t.Fatalf("read: %v", err)
	}
	if !bytes.Equal(got, payload) {
		t.Fatalf("got %q, want %q", got, payload)
	}

	dials := dialer.recordedDials()
	if len(dials) != 1 || dials[0] != "tcp4:100.64.0.10:47989" {
		t.Fatalf("unexpected dials: %v", dials)
	}
}

func TestLoopbackTCPForwarderPropagatesServerFINWhileClientWriteOpen(t *testing.T) {
	// Mirrors RtspConnection.c: client writes request without closing write half,
	// then loops recv() until server closes the TCP socket (FIN/EOF).
	rtspLn, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen rtsp mock: %v", err)
	}
	defer rtspLn.Close()
	go func() {
		c, err := rtspLn.Accept()
		if err != nil {
			return
		}
		defer c.Close()
		buf := make([]byte, 64)
		_, _ = c.Read(buf)
		_, _ = c.Write([]byte("RTSP/1.0 200 OK\r\n\r\n"))
		// Immediately close without waiting for client FIN
	}()

	localLn, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen local: %v", err)
	}
	dialer := &mockDialer{tcpAddr: rtspLn.Addr().String()}
	fwd := NewLoopbackTCPForwarder(context.Background(), localLn, dialer, "100.64.0.10:48010")
	defer fwd.Close()

	conn, err := net.DialTimeout("tcp4", fwd.Addr().String(), 2*time.Second)
	if err != nil {
		t.Fatalf("dial forwarder: %v", err)
	}
	defer conn.Close()

	_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
	if _, err := conn.Write([]byte("OPTIONS * RTSP/1.0\r\n\r\n")); err != nil {
		t.Fatalf("write: %v", err)
	}
	// Do NOT call CloseWrite() — read until EOF just like RtspConnection.c
	got, err := io.ReadAll(conn)
	if err != nil {
		t.Fatalf("read until FIN/EOF failed: %v", err)
	}
	if string(got) != "RTSP/1.0 200 OK\r\n\r\n" {
		t.Fatalf("got %q, want RTSP 200 OK", string(got))
	}
}

func TestLoopbackUDPForwarder(t *testing.T) {
	echoConn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 0})
	if err != nil {
		t.Fatalf("listen udp echo: %v", err)
	}
	defer echoConn.Close()
	go func() {
		buf := make([]byte, 2048)
		for {
			n, addr, err := echoConn.ReadFromUDP(buf)
			if err != nil {
				return
			}
			reply := append([]byte("echo:"), buf[:n]...)
			_, _ = echoConn.WriteToUDP(reply, addr)
		}
	}()

	localConn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 0})
	if err != nil {
		t.Fatalf("listen local udp: %v", err)
	}
	dialer := &mockDialer{udpAddr: echoConn.LocalAddr().String()}
	fwd := NewLoopbackUDPForwarder(context.Background(), localConn, dialer, "100.64.0.10:47998", 200*time.Millisecond)
	defer fwd.Close()

	clientConn, err := net.DialUDP("udp4", nil, fwd.Addr().(*net.UDPAddr))
	if err != nil {
		t.Fatalf("dial local udp: %v", err)
	}
	defer clientConn.Close()

	if _, err := clientConn.Write([]byte("frame-1")); err != nil {
		t.Fatalf("udp write: %v", err)
	}
	_ = clientConn.SetReadDeadline(time.Now().Add(2 * time.Second))
	buf := make([]byte, 128)
	n, err := clientConn.Read(buf)
	if err != nil {
		t.Fatalf("udp read: %v", err)
	}
	if string(buf[:n]) != "echo:frame-1" {
		t.Fatalf("got %q, want %q", string(buf[:n]), "echo:frame-1")
	}

	dials := dialer.recordedDials()
	if len(dials) != 1 || dials[0] != "udp4:100.64.0.10:47998" {
		t.Fatalf("unexpected dials: %v", dials)
	}

	// ResetSessions should close the cached UDP session so the next datagram dials fresh.
	fwd.ResetSessions()
	if _, err := clientConn.Write([]byte("frame-2")); err != nil {
		t.Fatalf("udp write after reset: %v", err)
	}
	_ = clientConn.SetReadDeadline(time.Now().Add(2 * time.Second))
	n, err = clientConn.Read(buf)
	if err != nil {
		t.Fatalf("udp read after reset: %v", err)
	}
	if string(buf[:n]) != "echo:frame-2" {
		t.Fatalf("got %q, want %q", string(buf[:n]), "echo:frame-2")
	}
	if dials = dialer.recordedDials(); len(dials) != 2 {
		t.Fatalf("expected 2 UDP dials after ResetSessions, got %d (%v)", len(dials), dials)
	}
}

func TestLoopbackProxySetTargetAndRetarget(t *testing.T) {
	echoLn, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen echo: %v", err)
	}
	defer echoLn.Close()
	go func() {
		for {
			c, err := echoLn.Accept()
			if err != nil {
				return
			}
			go func(conn net.Conn) {
				defer conn.Close()
				_, _ = io.Copy(conn, conn)
			}(c)
		}
	}()

	dialer := &mockDialer{tcpAddr: echoLn.Addr().String()}
	proxy := &LoopbackProxy{}
	defer proxy.Close()

	basePort := 54120
	if err := proxy.SetTarget(context.Background(), dialer, "100.64.0.20", basePort); err != nil {
		t.Fatalf("SetTarget: %v", err)
	}

	// Verify basePort TCP forwards to 100.64.0.20:54120
	c, err := net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", basePort), 2*time.Second)
	if err != nil {
		t.Fatalf("dial proxied basePort: %v", err)
	}
	_, _ = c.Write([]byte("ping"))
	_ = c.(*net.TCPConn).CloseWrite()
	resp, _ := io.ReadAll(c)
	_ = c.Close()
	if string(resp) != "ping" {
		t.Fatalf("got %q, want ping", string(resp))
	}

	// Empty targetIP stops forwarding cleanly
	if err := proxy.SetTarget(context.Background(), dialer, "", basePort); err != nil {
		t.Fatalf("SetTarget clear: %v", err)
	}
	if conn, err := net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", basePort), 200*time.Millisecond); err == nil {
		_ = conn.Close()
		t.Fatalf("expected loopback port to be closed after clearing target")
	}
}

func TestPeerConnectionModeAndStatusMapping(t *testing.T) {
	kDirect := key.NewNode().Public()
	kRelay := key.NewNode().Public()
	kIdle := key.NewNode().Public()

	st := &ipnstate.Status{
		BackendState: "Running",
		TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.1")},
		Peer: map[key.NodePublic]*ipnstate.PeerStatus{
			kDirect: {
				ID:           tailcfg.StableNodeID("node-direct"),
				HostName:     "mac-sl-server",
				DNSName:      "mac-sl-server.tail.ts.net.",
				TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.10")},
				OS:           "macOS",
				Online:       true,
				CurAddr:      "192.168.1.50:41641",
				Relay:        "hkg",
			},
			kRelay: {
				ID:           tailcfg.StableNodeID("node-relay"),
				HostName:     "win-sl-server",
				DNSName:      "win-sl-server.tail.ts.net.",
				TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.11")},
				OS:           "windows",
				Online:       true,
				CurAddr:      "",
				Relay:        "tok",
			},
			kIdle: {
				ID:           tailcfg.StableNodeID("node-idle"),
				HostName:     "linux-box",
				DNSName:      "linux-box.tail.ts.net.",
				TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.12")},
				OS:           "linux",
				Online:       false,
				CurAddr:      "",
				Relay:        "",
			},
		},
	}

	got := statusToState(st, "iphone-sl-ios")
	if len(got.Peers) != 3 {
		t.Fatalf("expected 3 peers, got %d", len(got.Peers))
	}

	byIP := make(map[string]Peer, len(got.Peers))
	for _, p := range got.Peers {
		byIP[p.IP] = p
	}

	if p := byIP["100.64.0.10"]; p.ConnectionMode != "direct" || p.Relay != "hkg" {
		t.Fatalf("direct peer mismatch: %+v", p)
	}
	if p := byIP["100.64.0.11"]; p.ConnectionMode != "relay" || p.Relay != "tok" {
		t.Fatalf("relay peer mismatch: %+v", p)
	}
	if p := byIP["100.64.0.12"]; p.ConnectionMode != "idle" || p.Relay != "" {
		t.Fatalf("idle peer mismatch: %+v", p)
	}

	// Verify top-level target mode derivation
	got.TargetIP = "100.64.0.10"
	applyTargetConnectionMode(&got)
	if got.ConnectionMode != "direct" || got.Relay != "" {
		t.Fatalf("expected direct target with empty top-level relay, got mode=%q relay=%q", got.ConnectionMode, got.Relay)
	}

	got.TargetIP = "100.64.0.11"
	applyTargetConnectionMode(&got)
	if got.ConnectionMode != "relay" || got.Relay != "tok" {
		t.Fatalf("expected relay target with relay=tok, got mode=%q relay=%q", got.ConnectionMode, got.Relay)
	}

	got.TargetIP = "100.64.0.12"
	applyTargetConnectionMode(&got)
	if got.ConnectionMode != "" || got.Relay != "" {
		t.Fatalf("expected empty top-level mode for idle peer, got mode=%q relay=%q", got.ConnectionMode, got.Relay)
	}

	got.TargetIP = "100.64.0.99"
	applyTargetConnectionMode(&got)
	if got.ConnectionMode != "" || got.Relay != "" {
		t.Fatalf("expected empty top-level mode for unknown peer, got mode=%q relay=%q", got.ConnectionMode, got.Relay)
	}

	got.TargetIP = ""
	applyTargetConnectionMode(&got)
	if got.ConnectionMode != "" || got.Relay != "" {
		t.Fatalf("expected empty top-level mode when targetIp is empty, got mode=%q relay=%q", got.ConnectionMode, got.Relay)
	}
}
