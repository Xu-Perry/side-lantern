package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/netip"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"tailscale.com/client/local"
	"tailscale.com/ipn"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/tailcfg"
	"tailscale.com/types/key"
)

type fakeDialer struct {
	mu       sync.Mutex
	dialed   []string
	tcpPorts map[string]string // logical remote addr -> actual loopback listener addr
	udpPorts map[string]string // logical remote addr -> actual loopback udp addr
}

func (d *fakeDialer) Dial(ctx context.Context, network, address string) (net.Conn, error) {
	d.mu.Lock()
	d.dialed = append(d.dialed, network+"|"+address)
	var mapped string
	if strings.HasPrefix(network, "tcp") {
		mapped = d.tcpPorts[address]
	} else {
		mapped = d.udpPorts[address]
	}
	d.mu.Unlock()
	if mapped == "" {
		return nil, errors.New("connection refused")
	}
	var nd net.Dialer
	return nd.DialContext(ctx, network, mapped)
}

func TestOutboundProxyForwardsTCPAndUDPWithoutManagementPort(t *testing.T) {
	// Start echo TCP server for remote HTTP port (47989)
	tcpEcho, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen tcp echo: %v", err)
	}
	defer tcpEcho.Close()
	go func() {
		for {
			c, err := tcpEcho.Accept()
			if err != nil {
				return
			}
			go func(conn net.Conn) {
				defer conn.Close()
				_, _ = io.Copy(conn, conn)
			}(c)
		}
	}()

	// Start echo UDP server for remote Video port (47998)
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

	dialer := &fakeDialer{
		tcpPorts: map[string]string{"100.64.0.50:47989": tcpEcho.Addr().String()},
		udpPorts: map[string]string{"100.64.0.50:47998": udpEcho.LocalAddr().String()},
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	proxy := &OutboundProxy{}
	ports, err := proxy.SelectTarget(ctx, dialer, "100.64.0.50", 47989)
	if err != nil {
		t.Fatalf("SelectTarget failed: %v", err)
	}
	defer proxy.Close()

	if ports.HTTPS == 0 || ports.HTTP == 0 || ports.RTSP == 0 || ports.Video == 0 || ports.Control == 0 || ports.Audio == 0 {
		t.Fatalf("expected all 6 ephemeral ports bound, got %+v", ports)
	}
	if !proxy.Active() {
		t.Fatalf("expected OutboundProxy to report Active()")
	}

	// Verify TCP forwarding through local HTTP loopback port.
	c, err := net.DialTimeout("tcp4", net.JoinHostPort("127.0.0.1", strconv.Itoa(ports.HTTP)), time.Second)
	if err != nil {
		t.Fatalf("dial local HTTP proxy: %v", err)
	}
	_, _ = c.Write([]byte("ping-http"))
	closeWrite(c)
	gotTCP, err := io.ReadAll(c)
	_ = c.Close()
	if err != nil || !bytes.Equal(gotTCP, []byte("ping-http")) {
		t.Fatalf("TCP proxy reply = %q, err=%v", gotTCP, err)
	}

	// Verify UDP forwarding through local Video loopback port.
	uc, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: ports.Video})
	if err != nil {
		t.Fatalf("dial local UDP proxy: %v", err)
	}
	defer uc.Close()
	_, _ = uc.Write([]byte("frame0"))
	_ = uc.SetReadDeadline(time.Now().Add(time.Second))
	buf := make([]byte, 64)
	n, err := uc.Read(buf)
	if err != nil || string(buf[:n]) != "udp:frame0" {
		t.Fatalf("UDP proxy reply = %q, err=%v", string(buf[:n]), err)
	}

	// Verify management port 47990 was never dialed or exposed.
	dialer.mu.Lock()
	udpDialsBefore := 0
	for _, dialed := range dialer.dialed {
		if strings.HasSuffix(dialed, ":47990") {
			t.Fatalf("management port must never be dialed: %v", dialer.dialed)
		}
		if strings.HasPrefix(dialed, "udp") {
			udpDialsBefore++
		}
	}
	dialer.mu.Unlock()

	// Idempotent re-select returns the same bound ports WITHOUT resetting active UDP sessions.
	ports2, err := proxy.SelectTarget(ctx, dialer, "100.64.0.50", 47989)
	if err != nil || ports2 != ports {
		t.Fatalf("expected idempotent SelectTarget to reuse ports: got %+v vs %+v, err=%v", ports2, ports, err)
	}
	_, _ = uc.Write([]byte("frame1"))
	_ = uc.SetReadDeadline(time.Now().Add(time.Second))
	n, err = uc.Read(buf)
	if err != nil || string(buf[:n]) != "udp:frame1" {
		t.Fatalf("UDP proxy reply after idempotent SelectTarget = %q, err=%v", string(buf[:n]), err)
	}
	dialer.mu.Lock()
	udpDialsAfter := 0
	for _, dialed := range dialer.dialed {
		if strings.HasPrefix(dialed, "udp") {
			udpDialsAfter++
		}
	}
	dialer.mu.Unlock()
	if udpDialsAfter != udpDialsBefore {
		t.Fatalf("idempotent SelectTarget reset active UDP session: dials before=%d after=%d", udpDialsBefore, udpDialsAfter)
	}

	// Invalid IP or out-of-range basePort is rejected.
	if _, err := proxy.SelectTarget(ctx, dialer, "not-an-ip", 47989); err == nil {
		t.Fatalf("expected error for invalid IP")
	}
	if _, err := proxy.SelectTarget(ctx, dialer, "100.64.0.50", 80); err == nil {
		t.Fatalf("expected error for invalid basePort")
	}

	if err := proxy.Close(); err != nil {
		t.Fatalf("Close failed: %v", err)
	}
	if proxy.Active() {
		t.Fatalf("expected Active() == false after Close")
	}
}

func TestProbeTCP(t *testing.T) {
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	defer ln.Close()
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			_ = c.Close()
		}
	}()

	dialer := &fakeDialer{
		tcpPorts: map[string]string{"100.64.0.88:47989": ln.Addr().String()},
	}
	if err := ProbeTCP(context.Background(), dialer, "100.64.0.88", 47989, 500*time.Millisecond); err != nil {
		t.Fatalf("ProbeTCP expected success, got %v", err)
	}
	if err := ProbeTCP(context.Background(), dialer, "100.64.0.99", 47989, 500*time.Millisecond); err == nil {
		t.Fatalf("ProbeTCP expected failure for unreachable peer")
	}
	if err := ProbeTCP(context.Background(), dialer, "100.64.0.88", 80, 500*time.Millisecond); err == nil {
		t.Fatalf("ProbeTCP expected failure for invalid basePort")
	}
}

type mockBidirectionalNode struct {
	mockStrictTsnetServer
	fakeDialer
	closed bool
}

func (m *mockBidirectionalNode) Close() error {
	m.closed = true
	return nil
}

type mockStatusClient struct {
	mu     sync.Mutex
	status *ipnstate.Status
}

func (c *mockStatusClient) Status(context.Context) (*ipnstate.Status, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.status, nil
}
func (c *mockStatusClient) StartLoginInteractive(context.Context) error { return nil }
func (c *mockStatusClient) Logout(context.Context) error                { return nil }
func (c *mockStatusClient) WatchIPNBus(context.Context, ipn.NotifyWatchOpt) (*local.IPNBusWatcher, error) {
	return nil, errors.New("not implemented")
}

func readEvents(t *testing.T, buf *bytes.Buffer) []Event {
	t.Helper()
	var events []Event
	for _, line := range strings.Split(strings.TrimSpace(buf.String()), "\n") {
		if strings.TrimSpace(line) == "" {
			continue
		}
		var ev Event
		if err := json.Unmarshal([]byte(line), &ev); err != nil {
			t.Fatalf("invalid event JSON %q: %v", line, err)
		}
		events = append(events, ev)
	}
	return events
}

func TestHelperBidirectionalCommands(t *testing.T) {
	probeTarget, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen probe target: %v", err)
	}
	defer probeTarget.Close()
	go func() {
		for {
			c, err := probeTarget.Accept()
			if err != nil {
				return
			}
			_ = c.Close()
		}
	}()

	var outBuf bytes.Buffer
	h := newHelper(newEmitterWithWriter(&outBuf))
	node := &mockBidirectionalNode{
		fakeDialer: fakeDialer{
			tcpPorts: map[string]string{"100.64.0.27:47989": probeTarget.Addr().String()},
		},
	}

	k1 := key.NewNode().Public()
	k2 := key.NewNode().Public()
	lc := &mockStatusClient{
		status: &ipnstate.Status{
			BackendState: "Running",
			TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.10")},
			Self: &ipnstate.PeerStatus{
				HostName:     "macbook-sl-server",
				DNSName:      "macbook-sl-server.tailnet.ts.net.",
				TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.10")},
			},
			Peer: map[key.NodePublic]*ipnstate.PeerStatus{
				k1: {
					ID:           tailcfg.StableNodeID("node-studio"),
					HostName:     "studio-pc-sl-server",
					DNSName:      "studio-pc-sl-server.tailnet.ts.net.",
					OS:           "windows",
					Online:       true,
					Active:       true,
					CurAddr:      "192.168.1.28:41641",
					TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.27")},
				},
				k2: {
					ID:           tailcfg.StableNodeID("node-phone"),
					HostName:     "iphone",
					DNSName:      "iphone.tailnet.ts.net.",
					OS:           "iOS",
					Online:       true,
					Relay:        "sin",
					TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.99")},
				},
			},
		},
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	// Start with hostingEnabled = false: inbound listeners must NOT bind!
	h.ctx = ctx
	h.cancel = cancel
	h.server = node
	h.lc = lc
	h.basePort = 47989
	h.hostname = "macbook-sl-server"
	h.hostingEnabled = false

	h.handleCommand(Command{Type: "status"})
	if h.proxy.Active() {
		t.Fatalf("expected inbound proxy inactive when hostingEnabled=false")
	}

	// Outbound select_target works even while hostingEnabled=false.
	h.handleCommand(Command{Type: "select_target", TargetIP: "100.64.0.27", BasePort: 47989})
	if !h.outbound.Active() {
		t.Fatalf("expected outbound proxy active after select_target")
	}

	// Toggle hosting ON dynamically -> inbound 6 ports bind, outbound stays active!
	h.handleCommand(Command{Type: "set_hosting", Enabled: boolPtr(true)})
	if !h.proxy.Active() {
		t.Fatalf("expected inbound proxy active after set_hosting true")
	}
	if !h.outbound.Active() {
		t.Fatalf("expected outbound proxy to remain active when enabling hosting")
	}
	if !slices.Equal(node.tcpAddrs, []string{":47984", ":47989", ":48010"}) {
		t.Fatalf("unexpected inbound TCP listeners: %v", node.tcpAddrs)
	}

	// Toggle hosting OFF dynamically -> inbound closes, Tailscale & outbound stay active!
	h.handleCommand(Command{Type: "set_hosting", Enabled: boolPtr(false)})
	if h.proxy.Active() {
		t.Fatalf("expected inbound proxy closed after set_hosting false")
	}
	if !h.outbound.Active() || node.closed {
		t.Fatalf("disabling hosting must not close Tailscale node or outbound proxy")
	}

	// refresh_peers emits sorted peers with sideLanternHost flag.
	h.handleCommand(Command{Type: "refresh_peers"})

	// probe_host emits probe_result asynchronously.
	h.handleCommand(Command{Type: "probe_host", RequestID: "req-1", TargetIP: "100.64.0.27", BasePort: 47989, TimeoutMs: 500})
	h.handleCommand(Command{Type: "probe_host", RequestID: "req-2", TargetIP: "100.64.0.99", BasePort: 47989, TimeoutMs: 500})
	h.watchWG.Wait()

	// clear_target closes outbound proxy.
	h.handleCommand(Command{Type: "clear_target"})
	if h.outbound.Active() {
		t.Fatalf("expected outbound proxy closed after clear_target")
	}

	events := readEvents(t, &outBuf)
	var sawTargetReady, sawTargetCleared, sawProbeOK, sawProbeFail, sawPeers bool
	for _, ev := range events {
		switch ev.Type {
		case "target_ready":
			if ev.TargetIP == "100.64.0.27" && ev.BasePort == 47989 && ev.LocalPorts != nil && ev.LocalPorts.HTTP > 0 {
				sawTargetReady = true
			}
		case "target_cleared":
			sawTargetCleared = true
		case "probe_result":
			if ev.RequestID == "req-1" && ev.OK != nil && *ev.OK {
				sawProbeOK = true
			}
			if ev.RequestID == "req-2" && ev.OK != nil && !*ev.OK && ev.Error != "" {
				sawProbeFail = true
			}
		case "peers":
			if ev.Peers != nil && len(*ev.Peers) == 2 {
				p := *ev.Peers
				if p[0].Hostname == "studio-pc-sl-server" && p[0].SideLanternHost && p[0].ConnectionMode == "direct" && !p[1].SideLanternHost {
					sawPeers = true
				}
			}
		}
	}
	if !sawTargetReady || !sawTargetCleared || !sawProbeOK || !sawProbeFail || !sawPeers {
		t.Fatalf("missing expected events: targetReady=%v targetCleared=%v probeOK=%v probeFail=%v peers=%v\nevents=%+v",
			sawTargetReady, sawTargetCleared, sawProbeOK, sawProbeFail, sawPeers, events)
	}

	h.stop()
	if !node.closed {
		t.Fatalf("expected node closed on stop")
	}
}

type blockingStatusClient struct {
	entered chan struct{}
	release chan struct{}
	status  *ipnstate.Status
}

func (c *blockingStatusClient) Status(context.Context) (*ipnstate.Status, error) {
	select {
	case c.entered <- struct{}{}:
	default:
	}
	<-c.release
	return c.status, nil
}
func (c *blockingStatusClient) StartLoginInteractive(context.Context) error { return nil }
func (c *blockingStatusClient) Logout(context.Context) error                { return nil }
func (c *blockingStatusClient) WatchIPNBus(context.Context, ipn.NotifyWatchOpt) (*local.IPNBusWatcher, error) {
	return nil, errors.New("not implemented")
}

func TestRefreshStatusDoesNotReopenHostingAfterDisableRace(t *testing.T) {
	var outBuf bytes.Buffer
	h := newHelper(newEmitterWithWriter(&outBuf))
	node := &mockBidirectionalNode{}
	lc := &blockingStatusClient{
		entered: make(chan struct{}, 1),
		release: make(chan struct{}),
		status: &ipnstate.Status{
			BackendState: "Running",
			TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.10")},
			Self: &ipnstate.PeerStatus{
				HostName:     "macbook-sl-server",
				TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.10")},
			},
		},
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	h.ctx = ctx
	h.cancel = cancel
	h.server = node
	h.lc = lc
	h.basePort = 47989
	h.hostname = "macbook-sl-server"
	h.hostingEnabled = true

	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		h.refreshStatus()
	}()

	<-lc.entered
	// Disable hosting while refreshStatus() is blocked inside lc.Status().
	h.mu.Lock()
	h.hostingEnabled = false
	h.mu.Unlock()
	close(lc.release)
	wg.Wait()

	if h.proxy.Active() {
		t.Fatalf("refreshStatus() re-opened inbound hosting after hostingEnabled became false")
	}
	h.stop()
}

func TestProbeHostAndStopDoNotRaceOnWaitGroup(t *testing.T) {
	var outBuf bytes.Buffer
	h := newHelper(newEmitterWithWriter(&outBuf))
	node := &mockBidirectionalNode{}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	h.ctx = ctx
	h.cancel = cancel
	h.server = node
	h.basePort = 47989

	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func(id int) {
			defer wg.Done()
			h.probeHost(Command{
				Type:      "probe_host",
				RequestID: "r-" + strconv.Itoa(id),
				TargetIP:  "100.64.0.99",
				BasePort:  47989,
				TimeoutMs: 200,
			})
		}(i)
	}
	h.stop()
	wg.Wait()
}
