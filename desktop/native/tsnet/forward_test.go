package main

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"net"
	"net/netip"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestTCPForwarderPassthrough(t *testing.T) {
	targetLn, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen target: %v", err)
	}
	defer targetLn.Close()

	go func() {
		for {
			c, err := targetLn.Accept()
			if err != nil {
				return
			}
			go func(conn net.Conn) {
				defer conn.Close()
				_, _ = io.Copy(conn, conn)
			}(c)
		}
	}()

	proxyLn, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen proxy: %v", err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	targetPort := targetLn.Addr().(*net.TCPAddr).Port
	fwd := NewTCPForwarder(ctx, proxyLn, targetPort)
	defer fwd.Close()

	client, err := net.DialTimeout("tcp4", proxyLn.Addr().String(), time.Second)
	if err != nil {
		t.Fatalf("dial proxy: %v", err)
	}
	defer client.Close()

	payload := []byte("hello-gamestream-tls")
	if _, err := client.Write(payload); err != nil {
		t.Fatalf("write payload: %v", err)
	}
	closeWrite(client)
	reply, err := io.ReadAll(client)
	if err != nil {
		t.Fatalf("read reply: %v", err)
	}
	if !bytes.Equal(reply, payload) {
		t.Fatalf("reply = %q, want %q", reply, payload)
	}
}

func TestUDPForwarderIsolatesPerClientAndReapsIdle(t *testing.T) {
	targetConn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 0})
	if err != nil {
		t.Fatalf("listen target udp: %v", err)
	}
	defer targetConn.Close()

	var seenMu sync.Mutex
	seenAddrs := map[string]string{}
	go func() {
		buf := make([]byte, 2048)
		for {
			n, addr, err := targetConn.ReadFromUDP(buf)
			if err != nil {
				return
			}
			msg := string(buf[:n])
			seenMu.Lock()
			seenAddrs[msg] = addr.String()
			seenMu.Unlock()
			_, _ = targetConn.WriteToUDP(append([]byte("ack:"), buf[:n]...), addr)
		}
	}()

	proxyPC, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen proxy udp: %v", err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	targetPort := targetConn.LocalAddr().(*net.UDPAddr).Port
	fwd := NewUDPForwarder(ctx, proxyPC, targetPort, 60*time.Millisecond)
	defer fwd.Close()

	proxyAddr := proxyPC.LocalAddr().(*net.UDPAddr)
	c1, err := net.DialUDP("udp4", nil, proxyAddr)
	if err != nil {
		t.Fatalf("dial c1: %v", err)
	}
	defer c1.Close()

	c2, err := net.DialUDP("udp4", nil, proxyAddr)
	if err != nil {
		t.Fatalf("dial c2: %v", err)
	}
	defer c2.Close()

	if _, err := c1.Write([]byte("client-one")); err != nil {
		t.Fatalf("c1 write: %v", err)
	}
	if _, err := c2.Write([]byte("client-two")); err != nil {
		t.Fatalf("c2 write: %v", err)
	}

	readReply := func(c *net.UDPConn) string {
		_ = c.SetReadDeadline(time.Now().Add(time.Second))
		buf := make([]byte, 256)
		n, err := c.Read(buf)
		if err != nil {
			t.Fatalf("read reply: %v", err)
		}
		return string(buf[:n])
	}
	if got := readReply(c1); got != "ack:client-one" {
		t.Fatalf("c1 got %q", got)
	}
	if got := readReply(c2); got != "ack:client-two" {
		t.Fatalf("c2 got %q", got)
	}

	seenMu.Lock()
	addr1 := seenAddrs["client-one"]
	addr2 := seenAddrs["client-two"]
	seenMu.Unlock()
	if addr1 == "" || addr2 == "" || addr1 == addr2 {
		t.Fatalf("expected distinct loopback sockets per client, got %q and %q", addr1, addr2)
	}

	deadline := time.Now().Add(500 * time.Millisecond)
	for time.Now().Before(deadline) {
		fwd.mu.Lock()
		remaining := len(fwd.sessions)
		fwd.mu.Unlock()
		if remaining == 0 {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("expected idle UDP sessions to be reaped")
}

type mockStrictTsnetServer struct {
	mu          sync.Mutex
	tcpAddrs    []string
	udpAddrs    []string
	closedCount int
}

type noopListener struct {
	mu     *sync.Mutex
	closed *int
	ch     chan struct{}
}

func (l *noopListener) Accept() (net.Conn, error) {
	<-l.ch
	return nil, net.ErrClosed
}

func (l *noopListener) Close() error {
	l.mu.Lock()
	*l.closed++
	l.mu.Unlock()
	select {
	case <-l.ch:
	default:
		close(l.ch)
	}
	return nil
}

func (l *noopListener) Addr() net.Addr { return &net.TCPAddr{} }

type noopPacketConn struct {
	mu     *sync.Mutex
	closed *int
	ch     chan struct{}
}

func (p *noopPacketConn) ReadFrom([]byte) (int, net.Addr, error) {
	<-p.ch
	return 0, nil, net.ErrClosed
}

func (p *noopPacketConn) WriteTo(b []byte, _ net.Addr) (int, error) { return len(b), nil }

func (p *noopPacketConn) Close() error {
	p.mu.Lock()
	*p.closed++
	p.mu.Unlock()
	select {
	case <-p.ch:
	default:
		close(p.ch)
	}
	return nil
}

func (p *noopPacketConn) LocalAddr() net.Addr                { return &net.UDPAddr{} }
func (p *noopPacketConn) SetDeadline(time.Time) error      { return nil }
func (p *noopPacketConn) SetReadDeadline(time.Time) error  { return nil }
func (p *noopPacketConn) SetWriteDeadline(time.Time) error { return nil }

func (m *mockStrictTsnetServer) Listen(_ string, addr string) (net.Listener, error) {
	m.mu.Lock()
	m.tcpAddrs = append(m.tcpAddrs, addr)
	m.mu.Unlock()
	return &noopListener{mu: &m.mu, closed: &m.closedCount, ch: make(chan struct{})}, nil
}

func (m *mockStrictTsnetServer) ListenPacket(_ string, addr string) (net.PacketConn, error) {
	host, _, err := net.SplitHostPort(addr)
	if err != nil {
		return nil, err
	}
	if host == "" {
		return nil, fmt.Errorf("address must be a valid IP")
	}
	parsed, err := netip.ParseAddr(host)
	if err != nil || !parsed.IsValid() || parsed.IsUnspecified() {
		return nil, fmt.Errorf("address must be a valid IP")
	}
	m.mu.Lock()
	m.udpAddrs = append(m.udpAddrs, addr)
	m.mu.Unlock()
	return &noopPacketConn{mu: &m.mu, closed: &m.closedCount, ch: make(chan struct{})}, nil
}

func TestPortProxyBindsConcreteUDPAddresses(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	mock := &mockStrictTsnetServer{}
	proxy := &PortProxy{}

	if err := proxy.Start(ctx, mock, 47989, nil); err == nil {
		t.Fatalf("expected error when bindIPs is empty")
	}

	if err := proxy.Start(ctx, mock, 47989, []string{"100.64.0.10", "100.64.0.10"}); err != nil {
		t.Fatalf("Start failed: %v", err)
	}
	if !slices.Equal(mock.tcpAddrs, []string{":47984", ":47989", ":48010"}) {
		t.Fatalf("unexpected TCP listeners: %v", mock.tcpAddrs)
	}
	if !slices.Equal(mock.udpAddrs, []string{"100.64.0.10:47998", "100.64.0.10:47999", "100.64.0.10:48000"}) {
		t.Fatalf("unexpected UDP listeners: %v", mock.udpAddrs)
	}

	// Idempotent when called again with the same bind IPs.
	if err := proxy.Start(ctx, mock, 47989, []string{"100.64.0.10"}); err != nil {
		t.Fatalf("idempotent Start failed: %v", err)
	}
	if len(mock.udpAddrs) != 3 {
		t.Fatalf("expected idempotent Start not to rebind, got %d UDP binds", len(mock.udpAddrs))
	}

	// Rebinds cleanly when Tailscale IP changes.
	if err := proxy.Start(ctx, mock, 47989, []string{"100.64.0.20"}); err != nil {
		t.Fatalf("rebind Start failed: %v", err)
	}
	if len(mock.udpAddrs) != 6 || mock.closedCount != 6 {
		t.Fatalf("expected old 6 sockets closed and 3 new UDP sockets opened, got udp=%d closed=%d", len(mock.udpAddrs), mock.closedCount)
	}

	if err := proxy.Close(); err != nil {
		t.Fatalf("Close failed: %v", err)
	}
}

type chunkedReader struct {
	chunks [][]byte
	idx    int
}

func (r *chunkedReader) Read(p []byte) (int, error) {
	if r.idx >= len(r.chunks) {
		return 0, io.EOF
	}
	c := r.chunks[r.idx]
	r.idx++
	n := copy(p, c)
	return n, nil
}

func TestCopyWithRTSPServerPortRewriteSplitChunks(t *testing.T) {
	portMap := map[int]int{
		47998: 51001,
		47999: 51002,
		48000: 51003,
	}

	input := strings.Join([]string{
		"RTSP/1.0 200 OK\r\nCSeq: 2\r\nTransport: unicast;server_port=47998-47999;source=100.64.0.50\r\n\r\n",
		"RTSP/1.0 200 OK\r\nCSeq: 3\r\nTransport: unicast;server_port=47999\r\n\r\n",
		"RTSP/1.0 200 OK\r\nCSeq: 4\r\nTransport: unicast;server_port=48000;source=100.64.0.50\r\n\r\n",
		"RTSP/1.0 200 OK\r\nCSeq: 5\r\nTransport: unicast;server_port=12345;server_port=479980\r\n\r\n",
	}, "")

	want := strings.Join([]string{
		"RTSP/1.0 200 OK\r\nCSeq: 2\r\nTransport: unicast;server_port=51001-47999;source=100.64.0.50\r\n\r\n",
		"RTSP/1.0 200 OK\r\nCSeq: 3\r\nTransport: unicast;server_port=51002\r\n\r\n",
		"RTSP/1.0 200 OK\r\nCSeq: 4\r\nTransport: unicast;server_port=51003;source=100.64.0.50\r\n\r\n",
		"RTSP/1.0 200 OK\r\nCSeq: 5\r\nTransport: unicast;server_port=12345;server_port=479980\r\n\r\n",
	}, "")

	// Test 1-byte chunks, 3-byte chunks, 7-byte chunks, and full buffer.
	for _, chunkSize := range []int{1, 2, 3, 5, 7, 13, len(input)} {
		var chunks [][]byte
		raw := []byte(input)
		for i := 0; i < len(raw); i += chunkSize {
			end := i + chunkSize
			if end > len(raw) {
				end = len(raw)
			}
			chunks = append(chunks, raw[i:end])
		}
		var out bytes.Buffer
		if _, err := copyWithRTSPServerPortRewrite(&out, &chunkedReader{chunks: chunks}, portMap); err != nil {
			t.Fatalf("chunkSize=%d: unexpected error: %v", chunkSize, err)
		}
		if out.String() != want {
			t.Fatalf("chunkSize=%d:\ngot:  %q\nwant: %q", chunkSize, out.String(), want)
		}
	}
}

func TestOutboundProxyRewritesRTSPSetupServerPorts(t *testing.T) {
	rtspServer, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen mock rtsp: %v", err)
	}
	defer rtspServer.Close()

	go func() {
		conn, err := rtspServer.Accept()
		if err != nil {
			return
		}
		defer conn.Close()

		// Read client's RTSP SETUP request prefix.
		reqBuf := make([]byte, 256)
		_, _ = conn.Read(reqBuf)

		// Send responses split across awkward boundaries without closing early.
		chunks := []string{
			"RTSP/1.0 200 OK\r\nCSeq: 1\r\nTransport: unicast;serv",
			"er_port=479",
			"98\r\n\r\n",
			"RTSP/1.0 200 OK\r\nCSeq: 2\r\nTransport: unicast;server_port=47999;source=100.64.0.50\r\n\r\n",
			"RTSP/1.0 200 OK\r\nCSeq: 3\r\nTransport: unicast;server_port=48000-48001\r\n\r\n",
		}
		for _, ch := range chunks {
			_, _ = conn.Write([]byte(ch))
			time.Sleep(5 * time.Millisecond)
		}
	}()

	dialer := &fakeDialer{
		tcpPorts: map[string]string{
			"100.64.0.50:48010": rtspServer.Addr().String(),
		},
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	proxy := &OutboundProxy{}
	ports, err := proxy.SelectTarget(ctx, dialer, "100.64.0.50", 47989)
	if err != nil {
		t.Fatalf("SelectTarget failed: %v", err)
	}
	defer proxy.Close()

	client, err := net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", ports.RTSP), time.Second)
	if err != nil {
		t.Fatalf("dial local RTSP proxy: %v", err)
	}
	defer client.Close()

	if _, err := client.Write([]byte("SETUP streamid=video/0/0 RTSP/1.0\r\nCSeq: 1\r\n\r\n")); err != nil {
		t.Fatalf("write SETUP: %v", err)
	}
	_ = client.SetReadDeadline(time.Now().Add(2 * time.Second))
	gotBytes, err := io.ReadAll(client)
	if err != nil {
		t.Fatalf("read RTSP responses: %v", err)
	}
	got := string(gotBytes)

	wantVideo := fmt.Sprintf("server_port=%d\r\n", ports.Video)
	wantControl := fmt.Sprintf("server_port=%d;source=100.64.0.50", ports.Control)
	wantAudio := fmt.Sprintf("server_port=%d-48001", ports.Audio)

	if !strings.Contains(got, wantVideo) || !strings.Contains(got, wantControl) || !strings.Contains(got, wantAudio) {
		t.Fatalf("RTSP server_port rewrite mismatch:\ngot: %q\nwant video=%q control=%q audio=%q",
			got, wantVideo, wantControl, wantAudio)
	}
	if strings.Contains(got, "server_port=47998") || strings.Contains(got, "server_port=47999") || strings.Contains(got, "server_port=48000") {
		t.Fatalf("remote server_port leaked into RTSP response: %q", got)
	}
}
