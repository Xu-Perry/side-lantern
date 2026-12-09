package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	udpBufferSize       = 65536
	udpSocketBufferSize = 4 << 20 // 4 MiB
	defaultUDPIdle      = 120 * time.Second
	tcpDialTimeout      = 5 * time.Second
)

// PacketListener abstracts tsnet.Server.ListenPacket and Listen for testing.
type PacketListener interface {
	Listen(network, addr string) (net.Listener, error)
	ListenPacket(network, addr string) (net.PacketConn, error)
}

// TCPForwarder forwards L4 TCP connections from a listener directly to 127.0.0.1:targetPort.
type TCPForwarder struct {
	listener   net.Listener
	targetPort int
	ctx        context.Context
	cancel     context.CancelFunc
	wg         sync.WaitGroup
}

// NewTCPForwarder starts accepting connections on listener and forwarding to loopback targetPort.
func NewTCPForwarder(parent context.Context, listener net.Listener, targetPort int) *TCPForwarder {
	ctx, cancel := context.WithCancel(parent)
	f := &TCPForwarder{
		listener:   listener,
		targetPort: targetPort,
		ctx:        ctx,
		cancel:     cancel,
	}
	f.wg.Add(1)
	go f.acceptLoop()
	return f
}

func (f *TCPForwarder) acceptLoop() {
	defer f.wg.Done()
	for {
		clientConn, err := f.listener.Accept()
		if err != nil {
			return
		}
		f.wg.Add(1)
		go func(src net.Conn) {
			defer f.wg.Done()
			f.handleConn(src)
		}(clientConn)
	}
}

func (f *TCPForwarder) handleConn(src net.Conn) {
	defer src.Close()
	if tcpConn, ok := src.(*net.TCPConn); ok {
		_ = tcpConn.SetNoDelay(true)
	}

	dialer := net.Dialer{Timeout: tcpDialTimeout}
	dst, err := dialer.DialContext(f.ctx, "tcp4", fmt.Sprintf("127.0.0.1:%d", f.targetPort))
	if err != nil {
		return
	}
	defer dst.Close()
	if tcpConn, ok := dst.(*net.TCPConn); ok {
		_ = tcpConn.SetNoDelay(true)
	}

	done := make(chan struct{}, 2)
	go func() {
		<-f.ctx.Done()
		_ = src.Close()
		_ = dst.Close()
	}()
	go func() {
		_, _ = io.Copy(dst, src)
		closeWrite(dst)
		done <- struct{}{}
	}()
	go func() {
		_, _ = io.Copy(src, dst)
		closeWrite(src)
		done <- struct{}{}
	}()
	<-done
	<-done
}

func closeWrite(conn net.Conn) {
	if cw, ok := conn.(interface{ CloseWrite() error }); ok {
		if err := cw.CloseWrite(); err == nil {
			return
		}
	}
	_ = conn.Close()
}

// Close stops accepting new connections and waits for active transfers to exit.
func (f *TCPForwarder) Close() error {
	f.cancel()
	err := f.listener.Close()
	f.wg.Wait()
	return err
}

type udpSession struct {
	key        string
	remoteAddr net.Addr
	localConn  *net.UDPConn
	mu         sync.Mutex
	lastActive time.Time
}

func (s *udpSession) touch(now time.Time) {
	s.mu.Lock()
	s.lastActive = now
	s.mu.Unlock()
}

func (s *udpSession) idleFor(now time.Time) time.Duration {
	s.mu.Lock()
	d := now.Sub(s.lastActive)
	s.mu.Unlock()
	return d
}

// UDPForwarder relays datagrams between remote Tailscale peers and per-client loopback UDP sockets.
type UDPForwarder struct {
	packetConn  net.PacketConn
	targetAddr  *net.UDPAddr
	idleTimeout time.Duration
	ctx         context.Context
	cancel      context.CancelFunc

	mu       sync.Mutex
	sessions map[string]*udpSession
	bufPool  sync.Pool
	wg       sync.WaitGroup
}

// NewUDPForwarder binds a PacketConn to 127.0.0.1:targetPort with per-remote-address loopback sockets.
func NewUDPForwarder(parent context.Context, packetConn net.PacketConn, targetPort int, idleTimeout time.Duration) *UDPForwarder {
	if idleTimeout <= 0 {
		idleTimeout = defaultUDPIdle
	}
	ctx, cancel := context.WithCancel(parent)
	f := &UDPForwarder{
		packetConn:  packetConn,
		targetAddr:  &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: targetPort},
		idleTimeout: idleTimeout,
		ctx:         ctx,
		cancel:      cancel,
		sessions:    make(map[string]*udpSession),
		bufPool: sync.Pool{
			New: func() any {
				buf := make([]byte, udpBufferSize)
				return &buf
			},
		},
	}
	f.wg.Add(2)
	go f.readLoop()
	go f.reapLoop()
	return f
}

func (f *UDPForwarder) readLoop() {
	defer f.wg.Done()
	for {
		bufPtr := f.bufPool.Get().(*[]byte)
		n, remoteAddr, err := f.packetConn.ReadFrom(*bufPtr)
		if err != nil {
			f.bufPool.Put(bufPtr)
			return
		}
		sess, err := f.getOrCreateSession(remoteAddr)
		if err == nil && n > 0 {
			sess.touch(time.Now())
			_, _ = sess.localConn.Write((*bufPtr)[:n])
		}
		f.bufPool.Put(bufPtr)
	}
}

func (f *UDPForwarder) getOrCreateSession(remoteAddr net.Addr) (*udpSession, error) {
	key := remoteAddr.String()
	f.mu.Lock()
	if existing, ok := f.sessions[key]; ok {
		f.mu.Unlock()
		return existing, nil
	}
	if f.ctx.Err() != nil {
		f.mu.Unlock()
		return nil, f.ctx.Err()
	}
	localConn, err := net.DialUDP("udp4", nil, f.targetAddr)
	if err != nil {
		f.mu.Unlock()
		return nil, err
	}
	_ = localConn.SetReadBuffer(udpSocketBufferSize)
	_ = localConn.SetWriteBuffer(udpSocketBufferSize)

	sess := &udpSession{
		key:        key,
		remoteAddr: remoteAddr,
		localConn:  localConn,
		lastActive: time.Now(),
	}
	f.sessions[key] = sess
	f.wg.Add(1)
	go f.replyLoop(sess)
	f.mu.Unlock()
	return sess, nil
}

func (f *UDPForwarder) replyLoop(sess *udpSession) {
	defer f.wg.Done()
	defer f.removeSession(sess)
	for {
		bufPtr := f.bufPool.Get().(*[]byte)
		n, err := sess.localConn.Read(*bufPtr)
		if err != nil {
			f.bufPool.Put(bufPtr)
			return
		}
		if n > 0 {
			sess.touch(time.Now())
			_, _ = f.packetConn.WriteTo((*bufPtr)[:n], sess.remoteAddr)
		}
		f.bufPool.Put(bufPtr)
	}
}

func (f *UDPForwarder) removeSession(sess *udpSession) {
	_ = sess.localConn.Close()
	f.mu.Lock()
	if cur, ok := f.sessions[sess.key]; ok && cur == sess {
		delete(f.sessions, sess.key)
	}
	f.mu.Unlock()
}

func (f *UDPForwarder) reapLoop() {
	defer f.wg.Done()
	interval := f.idleTimeout / 2
	if interval < 25*time.Millisecond {
		interval = 25 * time.Millisecond
	}
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		select {
		case <-f.ctx.Done():
			return
		case now := <-ticker.C:
			var stale []*udpSession
			f.mu.Lock()
			for _, sess := range f.sessions {
				if sess.idleFor(now) > f.idleTimeout {
					stale = append(stale, sess)
				}
			}
			f.mu.Unlock()
			for _, sess := range stale {
				_ = sess.localConn.Close()
			}
		}
	}
}

// Close closes the packet listener and all active per-client UDP sessions.
func (f *UDPForwarder) Close() error {
	f.cancel()
	err := f.packetConn.Close()
	f.mu.Lock()
	for _, sess := range f.sessions {
		_ = sess.localConn.Close()
	}
	f.mu.Unlock()
	f.wg.Wait()
	return err
}

// PortProxy binds and manages all whitelisted GameStream TCP/UDP forwarders.
type PortProxy struct {
	mu       sync.Mutex
	boundKey string
	tcps     []*TCPForwarder
	udps     []*UDPForwarder
}

func normalizeBindIPs(raw []string) ([]string, error) {
	var v4 []string
	var v6 []string
	seen := make(map[string]struct{}, len(raw))
	for _, s := range raw {
		addr, err := netip.ParseAddr(strings.TrimSpace(s))
		if err != nil || !addr.IsValid() || addr.IsUnspecified() {
			continue
		}
		canonical := addr.String()
		if _, exists := seen[canonical]; exists {
			continue
		}
		seen[canonical] = struct{}{}
		if addr.Is4() {
			v4 = append(v4, canonical)
		} else {
			v6 = append(v6, canonical)
		}
	}
	ordered := append(v4, v6...)
	if len(ordered) == 0 {
		return nil, errors.New("tailscale node has no valid IP address to bind UDP listeners")
	}
	return ordered, nil
}

// Start binds all GameStream ports on srv and forwards them to 127.0.0.1.
func (p *PortProxy) Start(ctx context.Context, srv PacketListener, basePort int, bindIPs []string) error {
	spec, err := AllowedPorts(basePort)
	if err != nil {
		return err
	}
	ips, err := normalizeBindIPs(bindIPs)
	if err != nil {
		return err
	}
	key := fmt.Sprintf("%d|%s", basePort, strings.Join(ips, ","))

	p.mu.Lock()
	defer p.mu.Unlock()
	if p.boundKey == key && (len(p.tcps) > 0 || len(p.udps) > 0) {
		return nil
	}

	cleanup := func() {
		for _, f := range p.tcps {
			_ = f.Close()
		}
		for _, f := range p.udps {
			_ = f.Close()
		}
		p.tcps = nil
		p.udps = nil
		p.boundKey = ""
	}
	if len(p.tcps) > 0 || len(p.udps) > 0 {
		cleanup()
	}

	for _, port := range spec.TCP {
		ln, err := srv.Listen("tcp", fmt.Sprintf(":%d", port))
		if err != nil {
			cleanup()
			return fmt.Errorf("listen tcp:%d: %w", port, err)
		}
		p.tcps = append(p.tcps, NewTCPForwarder(ctx, ln, port))
	}

	for _, port := range spec.UDP {
		boundForPort := 0
		var lastErr error
		for i, ip := range ips {
			addr := net.JoinHostPort(ip, strconv.Itoa(port))
			pc, err := srv.ListenPacket("udp", addr)
			if err != nil {
				lastErr = err
				if i > 0 && boundForPort > 0 {
					log.Printf("tsnet secondary UDP listen skipped (%s): %v", addr, err)
					continue
				}
				cleanup()
				return fmt.Errorf("listen udp:%s: %w", addr, err)
			}
			p.udps = append(p.udps, NewUDPForwarder(ctx, pc, port, defaultUDPIdle))
			boundForPort++
		}
		if boundForPort == 0 && lastErr != nil {
			cleanup()
			return fmt.Errorf("listen udp:%d: %w", port, lastErr)
		}
	}

	p.boundKey = key
	return nil
}

// Close closes every active TCP and UDP forwarder.
func (p *PortProxy) Close() error {
	p.mu.Lock()
	tcps := p.tcps
	udps := p.udps
	p.tcps = nil
	p.udps = nil
	p.boundKey = ""
	p.mu.Unlock()

	var errs []error
	for _, f := range tcps {
		if err := f.Close(); err != nil {
			errs = append(errs, err)
		}
	}
	for _, f := range udps {
		if err := f.Close(); err != nil {
			errs = append(errs, err)
		}
	}
	return errors.Join(errs...)
}
