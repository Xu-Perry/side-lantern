package tsnetmobile

import (
	"context"
	"net"
	"testing"
	"time"

	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/adapters/gonet"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv4"
	"gvisor.dev/gvisor/pkg/tcpip/stack"
	"gvisor.dev/gvisor/pkg/tcpip/transport/udp"
	"gvisor.dev/gvisor/pkg/waiter"
)

type wrappedPacketConn struct {
	net.PacketConn
	tag string
}

type wrappedNetConn struct {
	net.Conn
}

type unwrapperConn struct {
	inner net.Conn
}

func (u *unwrapperConn) Unwrap() net.Conn { return u.inner }

func newTestGvisorUDPConn(t *testing.T) (*stack.Stack, tcpip.Endpoint, *gonet.UDPConn) {
	t.Helper()
	s := stack.New(stack.Options{
		NetworkProtocols:   []stack.NetworkProtocolFactory{ipv4.NewProtocol},
		TransportProtocols: []stack.TransportProtocolFactory{udp.NewProtocol},
	})
	var wq waiter.Queue
	ep, err := s.NewEndpoint(udp.ProtocolNumber, ipv4.ProtocolNumber, &wq)
	if err != nil {
		s.Destroy()
		t.Fatalf("NewEndpoint failed: %v", err)
	}
	return s, ep, gonet.NewUDPConn(&wq, ep)
}

func TestTuneUDPConnBuffersRaisesGvisorDefault(t *testing.T) {
	s, ep, conn := newTestGvisorUDPConn(t)
	defer s.Destroy()
	defer conn.Close()

	beforeRcv := ep.SocketOptions().GetReceiveBufferSize()
	if beforeRcv <= 0 || beforeRcv >= udp.MaxBufferSize {
		t.Fatalf("expected default gVisor UDP receive buffer well below %d, got %d", udp.MaxBufferSize, beforeRcv)
	}

	// Request above udp.MaxBufferSize to verify explicit endpoint limit clamping.
	rcv, snd, ok := tuneUDPConnBuffers(conn, udp.MaxBufferSize*2)
	if !ok {
		t.Fatalf("expected tuneUDPConnBuffers to succeed for *gonet.UDPConn")
	}
	if rcv != udp.MaxBufferSize || snd != udp.MaxBufferSize {
		t.Fatalf("expected clamped buffers (%d, %d), got (%d, %d)", udp.MaxBufferSize, udp.MaxBufferSize, rcv, snd)
	}
	if got := ep.SocketOptions().GetReceiveBufferSize(); got != udp.MaxBufferSize {
		t.Fatalf("endpoint receive buffer = %d, want %d", got, udp.MaxBufferSize)
	}
	if got := ep.SocketOptions().GetSendBufferSize(); got != udp.MaxBufferSize {
		t.Fatalf("endpoint send buffer = %d, want %d", got, udp.MaxBufferSize)
	}
}

func TestTuneUDPConnBuffersUnwrapsWrappers(t *testing.T) {
	t.Run("embedded PacketConn", func(t *testing.T) {
		s, _, conn := newTestGvisorUDPConn(t)
		defer s.Destroy()
		defer conn.Close()

		wrapped := &wrappedPacketConn{PacketConn: conn, tag: "tsnet-mobile"}
		rcv, snd, ok := tuneUDPConnBuffers(wrapped, udpSocketBufferSize)
		if !ok {
			t.Fatalf("expected tuneUDPConnBuffers to unwrap embedded net.PacketConn")
		}
		if rcv != udp.MaxBufferSize || snd != udp.MaxBufferSize {
			t.Fatalf("expected tuned buffers (%d, %d), got (%d, %d)", udp.MaxBufferSize, udp.MaxBufferSize, rcv, snd)
		}
	})

	t.Run("embedded net.Conn", func(t *testing.T) {
		s, _, conn := newTestGvisorUDPConn(t)
		defer s.Destroy()
		defer conn.Close()

		wrapped := &wrappedNetConn{Conn: conn}
		rcv, snd, ok := tuneUDPConnBuffers(wrapped, udpSocketBufferSize)
		if !ok {
			t.Fatalf("expected tuneUDPConnBuffers to unwrap embedded net.Conn")
		}
		if rcv != udp.MaxBufferSize || snd != udp.MaxBufferSize {
			t.Fatalf("expected tuned buffers (%d, %d), got (%d, %d)", udp.MaxBufferSize, udp.MaxBufferSize, rcv, snd)
		}
	})

	t.Run("Unwrap() net.Conn", func(t *testing.T) {
		s, _, conn := newTestGvisorUDPConn(t)
		defer s.Destroy()
		defer conn.Close()

		wrapped := &unwrapperConn{inner: conn}
		rcv, snd, ok := tuneUDPConnBuffers(wrapped, udpSocketBufferSize)
		if !ok {
			t.Fatalf("expected tuneUDPConnBuffers to unwrap Unwrap() net.Conn")
		}
		if rcv != udp.MaxBufferSize || snd != udp.MaxBufferSize {
			t.Fatalf("expected tuned buffers (%d, %d), got (%d, %d)", udp.MaxBufferSize, udp.MaxBufferSize, rcv, snd)
		}
	})
}

func TestTuneUDPConnBuffersOSConnAndNilSafe(t *testing.T) {
	if _, _, ok := tuneUDPConnBuffers(nil, udpSocketBufferSize); ok {
		t.Fatalf("expected nil conn to return ok=false")
	}
	if _, _, ok := tuneUDPConnBuffers("not-a-conn", udpSocketBufferSize); ok {
		t.Fatalf("expected non-conn to return ok=false")
	}

	osConn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 0})
	if err != nil {
		t.Fatalf("ListenUDP failed: %v", err)
	}
	defer osConn.Close()

	if _, _, ok := tuneUDPConnBuffers(osConn, 0); ok {
		t.Fatalf("expected zero targetBytes to return ok=false")
	}
	rcv, snd, ok := tuneUDPConnBuffers(osConn, 256<<10)
	if !ok || rcv != 256<<10 || snd != 256<<10 {
		t.Fatalf("expected OS UDPConn tuning to succeed with 256KiB, got rcv=%d snd=%d ok=%v", rcv, snd, ok)
	}
}

type gonetDialer struct {
	conn net.Conn
}

func (d *gonetDialer) Dial(context.Context, string, string) (net.Conn, error) {
	return d.conn, nil
}

func TestLoopbackUDPForwarderTunesDialedGonetUDPConn(t *testing.T) {
	s, ep, remoteConn := newTestGvisorUDPConn(t)
	defer s.Destroy()

	beforeRcv := ep.SocketOptions().GetReceiveBufferSize()
	if beforeRcv >= udp.MaxBufferSize {
		t.Fatalf("expected initial gVisor receive buffer below %d, got %d", udp.MaxBufferSize, beforeRcv)
	}

	localConn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 0})
	if err != nil {
		t.Fatalf("ListenUDP failed: %v", err)
	}

	fwd := NewLoopbackUDPForwarder(context.Background(), localConn, &gonetDialer{conn: remoteConn}, "100.64.0.10:47998", 5*time.Second)
	defer fwd.Close()

	sess, err := fwd.getOrCreateSession(&net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 41234})
	if err != nil {
		t.Fatalf("getOrCreateSession failed: %v", err)
	}
	if sess == nil {
		t.Fatalf("expected non-nil session")
	}

	if got := ep.SocketOptions().GetReceiveBufferSize(); got != udp.MaxBufferSize {
		t.Fatalf("forwarder dialed gVisor receive buffer = %d, want %d", got, udp.MaxBufferSize)
	}
	if got := ep.SocketOptions().GetSendBufferSize(); got != udp.MaxBufferSize {
		t.Fatalf("forwarder dialed gVisor send buffer = %d, want %d", got, udp.MaxBufferSize)
	}
}
