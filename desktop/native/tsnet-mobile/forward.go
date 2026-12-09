package tsnetmobile

import (
	"context"
	"errors"
	"fmt"
	"io"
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
	tcpDialTimeout      = 10 * time.Second
)

// Dialer abstracts tsnet.Server.Dial for unit testing.
type Dialer interface {
	Dial(ctx context.Context, network, address string) (net.Conn, error)
}

// LoopbackTCPForwarder accepts local TCP connections on 127.0.0.1 and dials targetAddr via Dialer.
type LoopbackTCPForwarder struct {
	listener   net.Listener
	dialer     Dialer
	targetAddr string
	ctx        context.Context
	cancel     context.CancelFunc
	wg         sync.WaitGroup
}

// NewLoopbackTCPForwarder starts accepting TCP connections on listener and forwarding to targetAddr.
func NewLoopbackTCPForwarder(parent context.Context, listener net.Listener, dialer Dialer, targetAddr string) *LoopbackTCPForwarder {
	ctx, cancel := context.WithCancel(parent)
	f := &LoopbackTCPForwarder{
		listener:   listener,
		dialer:     dialer,
		targetAddr: targetAddr,
		ctx:        ctx,
		cancel:     cancel,
	}
	f.wg.Add(1)
	go f.acceptLoop()
	return f
}

func (f *LoopbackTCPForwarder) acceptLoop() {
	defer f.wg.Done()
	for {
		src, err := f.listener.Accept()
		if err != nil {
			return
		}
		f.wg.Add(1)
		go func(c net.Conn) {
			defer f.wg.Done()
			f.handleConn(c)
		}(src)
	}
}

func (f *LoopbackTCPForwarder) handleConn(src net.Conn) {
	defer src.Close()
	if tcpConn, ok := src.(*net.TCPConn); ok {
		_ = tcpConn.SetNoDelay(true)
	}

	dialCtx, cancel := context.WithTimeout(f.ctx, tcpDialTimeout)
	dst, err := f.dialer.Dial(dialCtx, "tcp4", f.targetAddr)
	cancel()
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

// Addr returns the local listening address.
func (f *LoopbackTCPForwarder) Addr() net.Addr {
	return f.listener.Addr()
}

// Close stops accepting connections and waits for active relays to exit.
func (f *LoopbackTCPForwarder) Close() error {
	f.cancel()
	err := f.listener.Close()
	f.wg.Wait()
	return err
}

type udpClientSession struct {
	key        string
	clientAddr *net.UDPAddr
	remoteConn net.Conn
	mu         sync.Mutex
	lastActive time.Time
}

func (s *udpClientSession) touch(now time.Time) {
	s.mu.Lock()
	s.lastActive = now
	s.mu.Unlock()
}

func (s *udpClientSession) idleFor(now time.Time) time.Duration {
	s.mu.Lock()
	d := now.Sub(s.lastActive)
	s.mu.Unlock()
	return d
}

// LoopbackUDPForwarder relays UDP datagrams between 127.0.0.1 and a remote Tailscale peer via Dialer.
type LoopbackUDPForwarder struct {
	localConn   *net.UDPConn
	dialer      Dialer
	targetAddr  string
	idleTimeout time.Duration
	ctx         context.Context
	cancel      context.CancelFunc

	mu       sync.Mutex
	sessions map[string]*udpClientSession
	bufPool  sync.Pool
	wg       sync.WaitGroup
}

// NewLoopbackUDPForwarder binds a local UDP socket and forwards per-client sessions to targetAddr.
func NewLoopbackUDPForwarder(
	parent context.Context,
	localConn *net.UDPConn,
	dialer Dialer,
	targetAddr string,
	idleTimeout time.Duration,
) *LoopbackUDPForwarder {
	if idleTimeout <= 0 {
		idleTimeout = defaultUDPIdle
	}
	_ = localConn.SetReadBuffer(udpSocketBufferSize)
	_ = localConn.SetWriteBuffer(udpSocketBufferSize)

	ctx, cancel := context.WithCancel(parent)
	f := &LoopbackUDPForwarder{
		localConn:   localConn,
		dialer:      dialer,
		targetAddr:  targetAddr,
		idleTimeout: idleTimeout,
		ctx:         ctx,
		cancel:      cancel,
		sessions:    make(map[string]*udpClientSession),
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

// Addr returns the bound local UDP address.
func (f *LoopbackUDPForwarder) Addr() net.Addr {
	return f.localConn.LocalAddr()
}

func (f *LoopbackUDPForwarder) readLoop() {
	defer f.wg.Done()
	for {
		bufPtr := f.bufPool.Get().(*[]byte)
		n, clientAddr, err := f.localConn.ReadFromUDP(*bufPtr)
		if err != nil {
			f.bufPool.Put(bufPtr)
			return
		}
		sess, err := f.getOrCreateSession(clientAddr)
		if err == nil && n > 0 {
			sess.touch(time.Now())
			_, _ = sess.remoteConn.Write((*bufPtr)[:n])
		}
		f.bufPool.Put(bufPtr)
	}
}

func (f *LoopbackUDPForwarder) getOrCreateSession(clientAddr *net.UDPAddr) (*udpClientSession, error) {
	key := clientAddr.String()
	f.mu.Lock()
	if existing, ok := f.sessions[key]; ok {
		f.mu.Unlock()
		return existing, nil
	}
	if f.ctx.Err() != nil {
		f.mu.Unlock()
		return nil, f.ctx.Err()
	}
	f.mu.Unlock()

	dialCtx, cancel := context.WithTimeout(f.ctx, tcpDialTimeout)
	remoteConn, err := f.dialer.Dial(dialCtx, "udp4", f.targetAddr)
	cancel()
	if err != nil {
		return nil, err
	}

	f.mu.Lock()
	if existing, ok := f.sessions[key]; ok {
		f.mu.Unlock()
		_ = remoteConn.Close()
		return existing, nil
	}
	if f.ctx.Err() != nil {
		f.mu.Unlock()
		_ = remoteConn.Close()
		return nil, f.ctx.Err()
	}
	sess := &udpClientSession{
		key:        key,
		clientAddr: clientAddr,
		remoteConn: remoteConn,
		lastActive: time.Now(),
	}
	f.sessions[key] = sess
	f.wg.Add(1)
	go f.replyLoop(sess)
	f.mu.Unlock()
	return sess, nil
}

func (f *LoopbackUDPForwarder) replyLoop(sess *udpClientSession) {
	defer f.wg.Done()
	defer f.removeSession(sess)
	for {
		bufPtr := f.bufPool.Get().(*[]byte)
		n, err := sess.remoteConn.Read(*bufPtr)
		if err != nil {
			f.bufPool.Put(bufPtr)
			return
		}
		if n > 0 {
			sess.touch(time.Now())
			_, _ = f.localConn.WriteToUDP((*bufPtr)[:n], sess.clientAddr)
		}
		f.bufPool.Put(bufPtr)
	}
}

func (f *LoopbackUDPForwarder) removeSession(sess *udpClientSession) {
	_ = sess.remoteConn.Close()
	f.mu.Lock()
	if cur, ok := f.sessions[sess.key]; ok && cur == sess {
		delete(f.sessions, sess.key)
	}
	f.mu.Unlock()
}

func (f *LoopbackUDPForwarder) reapLoop() {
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
			var stale []*udpClientSession
			f.mu.Lock()
			for _, sess := range f.sessions {
				if sess.idleFor(now) > f.idleTimeout {
					stale = append(stale, sess)
				}
			}
			f.mu.Unlock()
			for _, sess := range stale {
				_ = sess.remoteConn.Close()
			}
		}
	}
}

// ResetSessions closes all active UDP sessions without closing the local listener,
// so subsequent datagrams dial fresh tsnet UDP connections.
func (f *LoopbackUDPForwarder) ResetSessions() {
	f.mu.Lock()
	sessions := make([]*udpClientSession, 0, len(f.sessions))
	for _, sess := range f.sessions {
		sessions = append(sessions, sess)
	}
	clear(f.sessions)
	f.mu.Unlock()

	for _, sess := range sessions {
		_ = sess.remoteConn.Close()
	}
}

// Close stops the local UDP listener and closes all active sessions.
func (f *LoopbackUDPForwarder) Close() error {
	f.cancel()
	err := f.localConn.Close()
	f.mu.Lock()
	for _, sess := range f.sessions {
		_ = sess.remoteConn.Close()
	}
	f.mu.Unlock()
	f.wg.Wait()
	return err
}

// LoopbackProxy manages the 6 GameStream loopback forwarders targeting one Tailnet peer at a time.
type LoopbackProxy struct {
	mu             sync.Mutex
	targetIP       string
	targetBasePort int
	tcps           []*LoopbackTCPForwarder
	udps           []*LoopbackUDPForwarder
}

// SetTarget starts or retargets the 127.0.0.1 forwarders for the 6 GameStream ports.
// Passing an empty targetIP stops forwarding without error.
func (p *LoopbackProxy) SetTarget(ctx context.Context, dialer Dialer, targetIP string, basePort int) error {
	cleanIP := strings.TrimSpace(targetIP)
	if cleanIP == "" {
		return p.Close()
	}
	parsed, err := netip.ParseAddr(cleanIP)
	if err != nil || !parsed.IsValid() || !parsed.Is4() {
		return fmt.Errorf("invalid target IPv4 address %q", targetIP)
	}
	if basePort == 0 {
		basePort = DefaultBasePort
	}
	spec, err := AllowedPorts(basePort)
	if err != nil {
		return err
	}
	if dialer == nil {
		return errors.New("tailscale dialer is not ready")
	}

	canonicalIP := parsed.String()
	p.mu.Lock()
	defer p.mu.Unlock()

	if p.targetIP == canonicalIP && p.targetBasePort == basePort && (len(p.tcps) > 0 || len(p.udps) > 0) {
		for _, f := range p.udps {
			f.ResetSessions()
		}
		return nil
	}

	p.closeLocked()

	cleanup := func() {
		p.closeLocked()
	}

	for _, port := range spec.TCP {
		ln, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", port))
		if err != nil {
			cleanup()
			return fmt.Errorf("listen 127.0.0.1:%d/tcp: %w", port, err)
		}
		targetAddr := net.JoinHostPort(canonicalIP, strconv.Itoa(port))
		p.tcps = append(p.tcps, NewLoopbackTCPForwarder(ctx, ln, dialer, targetAddr))
	}

	for _, port := range spec.UDP {
		pc, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: port})
		if err != nil {
			cleanup()
			return fmt.Errorf("listen 127.0.0.1:%d/udp: %w", port, err)
		}
		targetAddr := net.JoinHostPort(canonicalIP, strconv.Itoa(port))
		p.udps = append(p.udps, NewLoopbackUDPForwarder(ctx, pc, dialer, targetAddr, defaultUDPIdle))
	}

	p.targetIP = canonicalIP
	p.targetBasePort = basePort
	return nil
}

func (p *LoopbackProxy) closeLocked() {
	for _, f := range p.tcps {
		_ = f.Close()
	}
	for _, f := range p.udps {
		_ = f.Close()
	}
	p.tcps = nil
	p.udps = nil
	p.targetIP = ""
	p.targetBasePort = 0
}

// Close closes all active TCP and UDP loopback forwarders.
func (p *LoopbackProxy) Close() error {
	p.mu.Lock()
	tcps := p.tcps
	udps := p.udps
	p.tcps = nil
	p.udps = nil
	p.targetIP = ""
	p.targetBasePort = 0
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
