package tsnetmobile

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"tailscale.com/ipn"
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

	if p := byIP["100.64.0.10"]; p.ConnectionMode != "direct" || p.DirectIPFamily != "ipv4" || p.Relay != "hkg" {
		t.Fatalf("direct peer mismatch: %+v", p)
	}
	if p := byIP["100.64.0.11"]; p.ConnectionMode != "relay" || p.DirectIPFamily != "" || p.Relay != "tok" {
		t.Fatalf("relay peer mismatch: %+v", p)
	}
	if p := byIP["100.64.0.12"]; p.ConnectionMode != "idle" || p.DirectIPFamily != "" || p.Relay != "" {
		t.Fatalf("idle peer mismatch: %+v", p)
	}

	// Verify top-level target mode derivation
	got.TargetIP = "100.64.0.10"
	applyTargetConnectionMode(&got)
	if got.ConnectionMode != "direct" || got.DirectIPFamily != "ipv4" || got.Relay != "" {
		t.Fatalf("expected direct ipv4 target with empty top-level relay, got mode=%q family=%q relay=%q", got.ConnectionMode, got.DirectIPFamily, got.Relay)
	}

	got.TargetIP = "100.64.0.11"
	applyTargetConnectionMode(&got)
	if got.ConnectionMode != "relay" || got.DirectIPFamily != "" || got.Relay != "tok" {
		t.Fatalf("expected relay target with relay=tok, got mode=%q family=%q relay=%q", got.ConnectionMode, got.DirectIPFamily, got.Relay)
	}

	got.TargetIP = "100.64.0.12"
	applyTargetConnectionMode(&got)
	if got.ConnectionMode != "" || got.DirectIPFamily != "" || got.Relay != "" {
		t.Fatalf("expected empty top-level mode for idle peer, got mode=%q family=%q relay=%q", got.ConnectionMode, got.DirectIPFamily, got.Relay)
	}

	got.TargetIP = "100.64.0.99"
	applyTargetConnectionMode(&got)
	if got.ConnectionMode != "" || got.DirectIPFamily != "" || got.Relay != "" {
		t.Fatalf("expected empty top-level mode for unknown peer, got mode=%q family=%q relay=%q", got.ConnectionMode, got.DirectIPFamily, got.Relay)
	}

	got.TargetIP = ""
	applyTargetConnectionMode(&got)
	if got.ConnectionMode != "" || got.DirectIPFamily != "" || got.Relay != "" {
		t.Fatalf("expected empty top-level mode when targetIp is empty, got mode=%q family=%q relay=%q", got.ConnectionMode, got.DirectIPFamily, got.Relay)
	}
}

func TestDirectAddrIPFamilyAndTargetPropagation(t *testing.T) {
	cases := []struct {
		name    string
		curAddr string
		want    string
	}{
		{name: "ipv4", curAddr: "203.0.113.10:41642", want: "ipv4"},
		{name: "ipv6", curAddr: "[240e:3b4:1234::1]:41642", want: "ipv6"},
		{name: "ipv4-mapped ipv6", curAddr: "[::ffff:203.0.113.1]:41642", want: "ipv4"},
		{name: "empty", curAddr: "", want: ""},
		{name: "malformed", curAddr: "not-an-addr", want: ""},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := DirectAddrIPFamily(tc.curAddr); got != tc.want {
				t.Errorf("DirectAddrIPFamily(%q) = %q, want %q", tc.curAddr, got, tc.want)
			}
		})
	}

	st := &ipnstate.Status{
		BackendState: "Running",
		TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.1")},
		Peer: map[key.NodePublic]*ipnstate.PeerStatus{
			key.NewNode().Public(): {
				ID:           tailcfg.StableNodeID("node-v6"),
				HostName:     "v6-sl-server",
				TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.21")},
				Online:       true,
				CurAddr:      "[240e:3b4:5678::2]:41642",
				Relay:        "hkg",
			},
			key.NewNode().Public(): {
				ID:           tailcfg.StableNodeID("node-mapped"),
				HostName:     "mapped-sl-server",
				TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.22")},
				Online:       true,
				CurAddr:      "[::ffff:198.51.100.5]:41642",
			},
			key.NewNode().Public(): {
				ID:           tailcfg.StableNodeID("node-bad"),
				HostName:     "bad-sl-server",
				TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.23")},
				Online:       true,
				CurAddr:      "malformed",
			},
		},
	}

	got := statusToState(st, "iphone-sl-ios")
	got.TargetIP = "100.64.0.21"
	applyTargetConnectionMode(&got)
	if got.ConnectionMode != "direct" || got.DirectIPFamily != "ipv6" {
		t.Fatalf("v6 target mismatch: mode=%q family=%q", got.ConnectionMode, got.DirectIPFamily)
	}
	if !strings.Contains(got.MarshalJSONString(), `"directIpFamily":"ipv6"`) {
		t.Fatalf("expected directIpFamily ipv6 in JSON: %s", got.MarshalJSONString())
	}

	got.TargetIP = "100.64.0.22"
	applyTargetConnectionMode(&got)
	if got.ConnectionMode != "direct" || got.DirectIPFamily != "ipv4" {
		t.Fatalf("ipv4-mapped target mismatch: mode=%q family=%q", got.ConnectionMode, got.DirectIPFamily)
	}

	got.TargetIP = "100.64.0.23"
	applyTargetConnectionMode(&got)
	if got.ConnectionMode != "direct" || got.DirectIPFamily != "" {
		t.Fatalf("malformed target mismatch: mode=%q family=%q", got.ConnectionMode, got.DirectIPFamily)
	}
	// Verify omitempty on top-level State when DirectIPFamily is empty.
	var decoded map[string]any
	if err := json.Unmarshal([]byte(got.MarshalJSONString()), &decoded); err != nil {
		t.Fatalf("unmarshal state: %v", err)
	}
	if _, exists := decoded["directIpFamily"]; exists {
		t.Fatalf("expected directIpFamily omitted when empty, got %v", decoded["directIpFamily"])
	}
}

func startTCPEchoServer(t *testing.T, prefix string) (string, func()) {
	t.Helper()
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen tcp echo: %v", err)
	}
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go func(conn net.Conn) {
				defer conn.Close()
				if prefix == "" {
					_, _ = io.Copy(conn, conn)
					return
				}
				buf := make([]byte, 1024)
				n, err := conn.Read(buf)
				if err != nil || n == 0 {
					return
				}
				_, _ = conn.Write(append([]byte(prefix), buf[:n]...))
			}(c)
		}
	}()
	return ln.Addr().String(), func() { _ = ln.Close() }
}

func waitForCondition(t *testing.T, timeout time.Duration, cond func() bool, desc string) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if cond() {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for %s", desc)
}

func TestLoopbackProxyRebuildsWhenTCPOrUDPListenerDiesOrMarkedStale(t *testing.T) {
	tcpAddr, closeTCP := startTCPEchoServer(t, "")
	defer closeTCP()

	udpEcho, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 0})
	if err != nil {
		t.Fatalf("listen udp echo: %v", err)
	}
	defer udpEcho.Close()
	go func() {
		buf := make([]byte, 2048)
		for {
			n, addr, err := udpEcho.ReadFromUDP(buf)
			if err != nil {
				return
			}
			_, _ = udpEcho.WriteToUDP(append([]byte("udp:"), buf[:n]...), addr)
		}
	}()

	dialer := &mockDialer{tcpAddr: tcpAddr, udpAddr: udpEcho.LocalAddr().String()}
	proxy := &LoopbackProxy{}
	defer proxy.Close()

	basePort := 54220
	if err := proxy.SetTarget(context.Background(), dialer, "100.64.0.20", basePort); err != nil {
		t.Fatalf("initial SetTarget: %v", err)
	}
	if !proxy.IsAlive() {
		t.Fatalf("expected proxy to be alive after SetTarget")
	}

	// 1. Simulate OS killing one TCP listener unexpectedly while suspended.
	proxy.mu.Lock()
	oldTCP := proxy.tcps[1] // basePort TCP forwarder
	proxy.mu.Unlock()
	_ = oldTCP.listener.Close()

	waitForCondition(t, 2*time.Second, func() bool {
		return !oldTCP.IsAlive() && !proxy.IsAlive()
	}, "TCP forwarder alive=false after unexpected close")

	// Calling SetTarget with the SAME IP and basePort must rebuild instead of skipping.
	if err := proxy.SetTarget(context.Background(), dialer, "100.64.0.20", basePort); err != nil {
		t.Fatalf("SetTarget after TCP listener death: %v", err)
	}
	if !proxy.IsAlive() {
		t.Fatalf("expected proxy to be alive after TCP rebuild")
	}
	proxy.mu.Lock()
	rebuiltTCP := proxy.tcps[1]
	proxy.mu.Unlock()
	if rebuiltTCP == oldTCP {
		t.Fatalf("expected new LoopbackTCPForwarder instance after rebuild")
	}

	// Verify rebuilt TCP forwarding works end-to-end.
	conn, err := net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", basePort), 2*time.Second)
	if err != nil {
		t.Fatalf("dial rebuilt TCP forwarder: %v", err)
	}
	_, _ = conn.Write([]byte("after-tcp-rebuild"))
	_ = conn.(*net.TCPConn).CloseWrite()
	got, err := io.ReadAll(conn)
	_ = conn.Close()
	if err != nil || string(got) != "after-tcp-rebuild" {
		t.Fatalf("rebuilt TCP echo got %q (err=%v), want after-tcp-rebuild", string(got), err)
	}

	// 2. Simulate OS killing one UDP listener unexpectedly.
	proxy.mu.Lock()
	oldUDP := proxy.udps[0] // basePort + 9 UDP forwarder
	proxy.mu.Unlock()
	_ = oldUDP.localConn.Close()

	waitForCondition(t, 2*time.Second, func() bool {
		return !oldUDP.IsAlive() && !proxy.IsAlive()
	}, "UDP forwarder alive=false after unexpected close")

	if err := proxy.SetTarget(context.Background(), dialer, "100.64.0.20", basePort); err != nil {
		t.Fatalf("SetTarget after UDP listener death: %v", err)
	}
	if !proxy.IsAlive() {
		t.Fatalf("expected proxy to be alive after UDP rebuild")
	}

	udpClient, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: basePort + 9})
	if err != nil {
		t.Fatalf("dial rebuilt UDP forwarder: %v", err)
	}
	defer udpClient.Close()
	if _, err := udpClient.Write([]byte("hi")); err != nil {
		t.Fatalf("udp write: %v", err)
	}
	_ = udpClient.SetReadDeadline(time.Now().Add(2 * time.Second))
	buf := make([]byte, 64)
	n, err := udpClient.Read(buf)
	if err != nil || string(buf[:n]) != "udp:hi" {
		t.Fatalf("rebuilt UDP echo got %q (err=%v), want udp:hi", string(buf[:n]), err)
	}

	// 3. MarkStale forces rebuild on next SetTarget even while listeners are alive.
	proxy.mu.Lock()
	beforeStale := proxy.tcps[0]
	proxy.mu.Unlock()
	proxy.MarkStale()
	if err := proxy.SetTarget(context.Background(), dialer, "100.64.0.20", basePort); err != nil {
		t.Fatalf("SetTarget after MarkStale: %v", err)
	}
	proxy.mu.Lock()
	afterStale := proxy.tcps[0]
	proxy.mu.Unlock()
	if afterStale == beforeStale {
		t.Fatalf("expected MarkStale to force listener rebuild on SetTarget")
	}
}

type fakeWatcher struct {
	done chan struct{}
	once sync.Once
}

func (w *fakeWatcher) Next() (ipn.Notify, error) {
	<-w.done
	return ipn.Notify{}, io.EOF
}

func (w *fakeWatcher) Close() error {
	w.once.Do(func() { close(w.done) })
	return nil
}

type fakeBackend struct {
	mu       sync.Mutex
	startErr error
	statusFn func(ctx context.Context) (*ipnstate.Status, error)
	dialFn   func(ctx context.Context, network, address string) (net.Conn, error)
	kickFn   func()
	kicks    atomic.Int32
	closed   atomic.Bool
	dials    []string
	watchers []*fakeWatcher
}

func (b *fakeBackend) Start() error {
	return b.startErr
}

func (b *fakeBackend) Close() error {
	b.closed.Store(true)
	b.mu.Lock()
	watchers := append([]*fakeWatcher(nil), b.watchers...)
	b.mu.Unlock()
	for _, w := range watchers {
		_ = w.Close()
	}
	return nil
}

func (b *fakeBackend) Dial(ctx context.Context, network, address string) (net.Conn, error) {
	b.mu.Lock()
	b.dials = append(b.dials, network+":"+address)
	fn := b.dialFn
	b.mu.Unlock()
	if fn != nil {
		return fn(ctx, network, address)
	}
	return nil, errors.New("dial not configured")
}

func (b *fakeBackend) recordedDials() []string {
	b.mu.Lock()
	defer b.mu.Unlock()
	out := make([]string, len(b.dials))
	copy(out, b.dials)
	return out
}

func (b *fakeBackend) Status(ctx context.Context) (*ipnstate.Status, error) {
	b.mu.Lock()
	fn := b.statusFn
	b.mu.Unlock()
	if fn != nil {
		return fn(ctx)
	}
	return runningStatus(), nil
}

func (b *fakeBackend) StartLoginInteractive(ctx context.Context) error { return nil }
func (b *fakeBackend) Logout(ctx context.Context) error                { return nil }

func (b *fakeBackend) WatchIPNBus(ctx context.Context, mask ipn.NotifyWatchOpt) (ipnBusWatcher, error) {
	w := &fakeWatcher{done: make(chan struct{})}
	b.mu.Lock()
	b.watchers = append(b.watchers, w)
	b.mu.Unlock()
	go func() {
		<-ctx.Done()
		_ = w.Close()
	}()
	return w, nil
}

func (b *fakeBackend) KickNetwork() {
	b.kicks.Add(1)
	b.mu.Lock()
	fn := b.kickFn
	b.mu.Unlock()
	if fn != nil {
		fn()
	}
}

type recordingListener struct {
	mu     sync.Mutex
	states []State
}

func (l *recordingListener) OnStateChanged(stateJSON string) {
	var s State
	if err := json.Unmarshal([]byte(stateJSON), &s); err != nil {
		return
	}
	l.mu.Lock()
	l.states = append(l.states, s)
	l.mu.Unlock()
}

func (l *recordingListener) phases() []string {
	l.mu.Lock()
	defer l.mu.Unlock()
	out := make([]string, len(l.states))
	for i, s := range l.states {
		out[i] = s.Phase
	}
	return out
}

func (l *recordingListener) reset() {
	l.mu.Lock()
	l.states = nil
	l.mu.Unlock()
}

func runningStatus() *ipnstate.Status {
	kPeer := key.NewNode().Public()
	return &ipnstate.Status{
		BackendState: "Running",
		TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.1")},
		Peer: map[key.NodePublic]*ipnstate.PeerStatus{
			kPeer: {
				ID:           tailcfg.StableNodeID("peer-1"),
				HostName:     "mac-sl-server",
				DNSName:      "mac-sl-server.tail.ts.net.",
				TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.20")},
				OS:           "macOS",
				Online:       true,
				CurAddr:      "192.168.1.50:41641",
				Relay:        "hkg",
			},
		},
	}
}

func dialEchoFunc(echoAddr string) func(ctx context.Context, network, address string) (net.Conn, error) {
	return func(ctx context.Context, network, address string) (net.Conn, error) {
		var d net.Dialer
		return d.DialContext(ctx, "tcp4", echoAddr)
	}
}

func decodeClientState(t *testing.T, c *Client) State {
	t.Helper()
	var s State
	if err := json.Unmarshal([]byte(c.GetStateJSON()), &s); err != nil {
		t.Fatalf("unmarshal client state: %v", err)
	}
	return s
}

func TestClientResumeLightRecoverySuccess(t *testing.T) {
	echoAddr, closeEcho := startTCPEchoServer(t, "light:")
	defer closeEcho()

	listener := &recordingListener{}
	c, err := NewClient(t.TempDir(), "iphone-client", listener)
	if err != nil {
		t.Fatalf("NewClient: %v", err)
	}
	defer c.Stop()

	var created []*fakeBackend
	c.backendFactory = func(stateDir, hostname string) tsnetBackend {
		b := &fakeBackend{
			statusFn: func(ctx context.Context) (*ipnstate.Status, error) {
				return runningStatus(), nil
			},
			dialFn: dialEchoFunc(echoAddr),
		}
		created = append(created, b)
		return b
	}
	c.resumeHealthTimeout = 500 * time.Millisecond
	c.resumeStartTimeout = 2 * time.Second
	c.resumePollInterval = 15 * time.Millisecond

	if err := c.Start(); err != nil {
		t.Fatalf("Start: %v", err)
	}
	basePort := 54320
	if err := c.SetTarget("100.64.0.20", basePort); err != nil {
		t.Fatalf("SetTarget: %v", err)
	}

	c.mu.Lock()
	beforeTCP := c.proxy.tcps[0]
	c.mu.Unlock()
	listener.reset()

	if err := c.Resume(); err != nil {
		t.Fatalf("Resume light recovery failed: %v", err)
	}

	if len(created) != 1 {
		t.Fatalf("expected no fallback restart (1 backend), got %d backends", len(created))
	}
	if created[0].kicks.Load() != 1 {
		t.Fatalf("expected KickNetwork to be called once, got %d", created[0].kicks.Load())
	}

	// LoopbackProxy must have been forcefully rebuilt even though old listeners were alive.
	c.mu.Lock()
	afterTCP := c.proxy.tcps[0]
	c.mu.Unlock()
	if afterTCP == beforeTCP {
		t.Fatalf("expected Resume to force-rebuild LoopbackProxy listeners")
	}

	st := decodeClientState(t, c)
	if st.Phase != "running" || st.TargetIP != "100.64.0.20" || st.TargetBasePort != basePort {
		t.Fatalf("unexpected state after light Resume: %+v", st)
	}

	phases := listener.phases()
	if len(phases) < 2 || phases[0] != "recovering" || phases[len(phases)-1] != "running" {
		t.Fatalf("expected recovering -> running phase transition, got %v", phases)
	}

	// Verify forwarding still works after rebuild.
	conn, err := net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", basePort), 2*time.Second)
	if err != nil {
		t.Fatalf("dial rebuilt loopback: %v", err)
	}
	_, _ = conn.Write([]byte("ok"))
	_ = conn.(*net.TCPConn).CloseWrite()
	got, _ := io.ReadAll(conn)
	_ = conn.Close()
	if string(got) != "light:ok" {
		t.Fatalf("got %q, want light:ok", string(got))
	}
}

func TestClientResumeFallbackRestartPreservesTargetAndRecovers(t *testing.T) {
	echoV1, closeV1 := startTCPEchoServer(t, "v1:")
	defer closeV1()
	echoV2, closeV2 := startTCPEchoServer(t, "v2:")
	defer closeV2()

	listener := &recordingListener{}
	c, err := NewClient(t.TempDir(), "iphone-client", listener)
	if err != nil {
		t.Fatalf("NewClient: %v", err)
	}
	defer c.Stop()

	var mu sync.Mutex
	var created []*fakeBackend
	var firstStatusFail atomic.Bool
	c.backendFactory = func(stateDir, hostname string) tsnetBackend {
		mu.Lock()
		idx := len(created)
		var b *fakeBackend
		if idx == 0 {
			b = &fakeBackend{
				statusFn: func(ctx context.Context) (*ipnstate.Status, error) {
					if firstStatusFail.Load() {
						return nil, errors.New("control plane wedged")
					}
					return runningStatus(), nil
				},
				dialFn: dialEchoFunc(echoV1),
			}
		} else {
			var calls atomic.Int32
			b = &fakeBackend{
				statusFn: func(ctx context.Context) (*ipnstate.Status, error) {
					if calls.Add(1) == 1 {
						return &ipnstate.Status{BackendState: "Starting"}, nil
					}
					return runningStatus(), nil
				},
				dialFn: dialEchoFunc(echoV2),
			}
		}
		created = append(created, b)
		mu.Unlock()
		return b
	}
	c.resumeHealthTimeout = 300 * time.Millisecond
	c.resumeStartTimeout = 2 * time.Second
	c.resumePollInterval = 15 * time.Millisecond

	if err := c.Start(); err != nil {
		t.Fatalf("Start: %v", err)
	}
	basePort := 54420
	if err := c.SetTarget("100.64.0.20", basePort); err != nil {
		t.Fatalf("SetTarget: %v", err)
	}

	// Make light recovery fail on backend #1.
	firstStatusFail.Store(true)
	listener.reset()

	if err := c.Resume(); err != nil {
		t.Fatalf("Resume fallback restart failed: %v", err)
	}

	if len(created) != 2 {
		t.Fatalf("expected fallback restart to create 2nd backend, got %d", len(created))
	}
	if !created[0].closed.Load() {
		t.Fatalf("expected old wedged backend to be closed")
	}

	st := decodeClientState(t, c)
	if st.Phase != "running" || st.TargetIP != "100.64.0.20" || st.TargetBasePort != basePort {
		t.Fatalf("expected target preserved after fallback restart, got %+v", st)
	}

	// Ensure we never flashed "stopped" during fallback recovery.
	phases := listener.phases()
	for _, p := range phases {
		if p == "stopped" {
			t.Fatalf("unexpected stopped phase during fallback resume: %v", phases)
		}
	}
	if len(phases) < 2 || phases[0] != "recovering" || phases[len(phases)-1] != "running" {
		t.Fatalf("expected recovering -> running transitions, got %v", phases)
	}

	// Verify 127.0.0.1:basePort now forwards through backend #2 (echoV2).
	conn, err := net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", basePort), 2*time.Second)
	if err != nil {
		t.Fatalf("dial restored loopback: %v", err)
	}
	_, _ = conn.Write([]byte("hello"))
	_ = conn.(*net.TCPConn).CloseWrite()
	got, _ := io.ReadAll(conn)
	_ = conn.Close()
	if string(got) != "v2:hello" {
		t.Fatalf("got %q, want v2:hello", string(got))
	}
}

func TestClientResumeFallbackRestartOnProbeFailureAndErrorRetry(t *testing.T) {
	echoAddr, closeEcho := startTCPEchoServer(t, "recovered:")
	defer closeEcho()

	c, err := NewClient(t.TempDir(), "iphone-client", nil)
	if err != nil {
		t.Fatalf("NewClient: %v", err)
	}
	defer c.Stop()

	var attempt atomic.Int32
	c.backendFactory = func(stateDir, hostname string) tsnetBackend {
		n := attempt.Add(1)
		switch n {
		case 1:
			// Backend 1 reports Running, but target Dial fails -> triggers Step C fallback.
			return &fakeBackend{
				statusFn: func(ctx context.Context) (*ipnstate.Status, error) { return runningStatus(), nil },
				dialFn: func(ctx context.Context, network, address string) (net.Conn, error) {
					return nil, errors.New("stale wireguard path")
				},
			}
		case 2:
			// Backend 2 fails to start -> Resume enters Error while preserving target.
			return &fakeBackend{
				startErr: errors.New("temporary restart failure"),
			}
		default:
			// Backend 3 succeeds on retry -> target is restored automatically.
			return &fakeBackend{
				statusFn: func(ctx context.Context) (*ipnstate.Status, error) { return runningStatus(), nil },
				dialFn:   dialEchoFunc(echoAddr),
			}
		}
	}
	c.resumeHealthTimeout = 300 * time.Millisecond
	c.resumeStartTimeout = 2 * time.Second
	c.resumePollInterval = 15 * time.Millisecond

	if err := c.Start(); err != nil {
		t.Fatalf("Start: %v", err)
	}
	basePort := 54520
	if err := c.SetTarget("100.64.0.20", basePort); err != nil {
		t.Fatalf("SetTarget: %v", err)
	}

	// First Resume fails in Step B (dial fail) and Step C (backend #2 Start fails).
	if err := c.Resume(); err == nil {
		t.Fatalf("expected Resume to return error when fallback Start fails")
	}
	st := decodeClientState(t, c)
	if st.Phase != "error" || st.TargetIP != "100.64.0.20" || st.TargetBasePort != basePort {
		t.Fatalf("expected error phase with target preserved, got %+v", st)
	}

	// Retry Resume from error phase -> succeeds with backend #3 and preserves target.
	if err := c.Resume(); err != nil {
		t.Fatalf("retry Resume failed: %v", err)
	}
	st = decodeClientState(t, c)
	if st.Phase != "running" || st.TargetIP != "100.64.0.20" || st.TargetBasePort != basePort {
		t.Fatalf("expected running phase with target preserved after retry, got %+v", st)
	}
}

func TestClientProbeHostDoesNotDisruptActiveTargetForwarding(t *testing.T) {
	targetEcho, closeTargetEcho := startTCPEchoServer(t, "")
	defer closeTargetEcho()
	probeEcho, closeProbeEcho := startTCPEchoServer(t, "")
	defer closeProbeEcho()

	c, err := NewClient(t.TempDir(), "iphone-client", nil)
	if err != nil {
		t.Fatalf("NewClient: %v", err)
	}
	defer c.Stop()

	var backend *fakeBackend
	c.backendFactory = func(stateDir, hostname string) tsnetBackend {
		backend = &fakeBackend{
			statusFn: func(ctx context.Context) (*ipnstate.Status, error) { return runningStatus(), nil },
			dialFn: func(ctx context.Context, network, address string) (net.Conn, error) {
				var d net.Dialer
				switch address {
				case "100.64.0.20:54620":
					return d.DialContext(ctx, "tcp4", targetEcho)
				case "100.64.0.99:47989":
					return d.DialContext(ctx, "tcp4", probeEcho)
				default:
					return nil, fmt.Errorf("unreachable host %s", address)
				}
			},
		}
		return backend
	}

	if err := c.Start(); err != nil {
		t.Fatalf("Start: %v", err)
	}
	basePort := 54620
	if err := c.SetTarget("100.64.0.20", basePort); err != nil {
		t.Fatalf("SetTarget: %v", err)
	}

	// Keep an active TCP connection open through 127.0.0.1:basePort while probing another host.
	activeConn, err := net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", basePort), 2*time.Second)
	if err != nil {
		t.Fatalf("dial active target loopback: %v", err)
	}
	defer activeConn.Close()

	c.mu.Lock()
	beforeTCP := c.proxy.tcps[1]
	c.mu.Unlock()

	if _, err := activeConn.Write([]byte("before-probe")); err != nil {
		t.Fatalf("write before probe: %v", err)
	}
	buf := make([]byte, 64)
	_ = activeConn.SetReadDeadline(time.Now().Add(2 * time.Second))
	n, err := activeConn.Read(buf)
	if err != nil || string(buf[:n]) != "before-probe" {
		t.Fatalf("read before probe got %q (err=%v)", string(buf[:n]), err)
	}

	// Probe a different host (reachable) and another (unreachable).
	if err := c.ProbeHost("100.64.0.99", DefaultBasePort, 1000); err != nil {
		t.Fatalf("ProbeHost reachable host failed: %v", err)
	}
	if err := c.ProbeHost("100.64.0.200", DefaultBasePort, 500); err == nil {
		t.Fatalf("expected ProbeHost to fail for unreachable host")
	}

	// Existing 127.0.0.1 forwarder and active connection must remain untouched.
	c.mu.Lock()
	afterTCP := c.proxy.tcps[1]
	c.mu.Unlock()
	if afterTCP != beforeTCP {
		t.Fatalf("ProbeHost must not recreate or disturb active LoopbackProxy")
	}
	st := decodeClientState(t, c)
	if st.TargetIP != "100.64.0.20" || st.TargetBasePort != basePort {
		t.Fatalf("ProbeHost mutated active target: %+v", st)
	}

	if _, err := activeConn.Write([]byte("after-probe")); err != nil {
		t.Fatalf("write after probe: %v", err)
	}
	_ = activeConn.SetReadDeadline(time.Now().Add(2 * time.Second))
	n, err = activeConn.Read(buf)
	if err != nil || string(buf[:n]) != "after-probe" {
		t.Fatalf("active connection disrupted by ProbeHost: got %q (err=%v)", string(buf[:n]), err)
	}

	dials := backend.recordedDials()
	foundProbe := false
	for _, d := range dials {
		if d == "tcp4:100.64.0.99:47989" {
			foundProbe = true
			break
		}
	}
	if !foundProbe {
		t.Fatalf("expected direct probe dial tcp4:100.64.0.99:47989, got %v", dials)
	}
}

func TestClientResumeWhenStoppedAndConcurrentCoalescing(t *testing.T) {
	c, err := NewClient(t.TempDir(), "iphone-client", nil)
	if err != nil {
		t.Fatalf("NewClient: %v", err)
	}
	if err := c.Resume(); err == nil {
		t.Fatalf("expected Resume on stopped client to fail")
	}

	startedKick := make(chan struct{}, 1)
	releaseKick := make(chan struct{})
	var backend *fakeBackend
	c.backendFactory = func(stateDir, hostname string) tsnetBackend {
		backend = &fakeBackend{
			statusFn: func(ctx context.Context) (*ipnstate.Status, error) { return runningStatus(), nil },
			kickFn: func() {
				select {
				case startedKick <- struct{}{}:
				default:
				}
				<-releaseKick
			},
		}
		return backend
	}
	defer c.Stop()

	if err := c.Start(); err != nil {
		t.Fatalf("Start: %v", err)
	}

	var wg sync.WaitGroup
	errs := make([]error, 2)
	wg.Add(2)
	go func() {
		defer wg.Done()
		errs[0] = c.Resume()
	}()
	<-startedKick
	go func() {
		defer wg.Done()
		errs[1] = c.Resume()
	}()
	time.Sleep(30 * time.Millisecond)
	close(releaseKick)
	wg.Wait()

	if errs[0] != nil || errs[1] != nil {
		t.Fatalf("expected coalesced Resume calls to succeed, got %v", errs)
	}
	if backend.kicks.Load() != 1 {
		t.Fatalf("expected concurrent Resume calls to coalesce into 1 KickNetwork, got %d", backend.kicks.Load())
	}
}
