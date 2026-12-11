package main

import (
	"net"
	"testing"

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

func TestTuneUDPConnBuffersRaisesGvisorDefault(t *testing.T) {
	s := stack.New(stack.Options{
		NetworkProtocols:   []stack.NetworkProtocolFactory{ipv4.NewProtocol},
		TransportProtocols: []stack.TransportProtocolFactory{udp.NewProtocol},
	})
	defer s.Destroy()

	var wq waiter.Queue
	ep, err := s.NewEndpoint(udp.ProtocolNumber, ipv4.ProtocolNumber, &wq)
	if err != nil {
		t.Fatalf("NewEndpoint failed: %v", err)
	}
	conn := gonet.NewUDPConn(&wq, ep)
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

func TestTuneUDPConnBuffersUnwrapsTsnetPacketConnWrapper(t *testing.T) {
	s := stack.New(stack.Options{
		NetworkProtocols:   []stack.NetworkProtocolFactory{ipv4.NewProtocol},
		TransportProtocols: []stack.TransportProtocolFactory{udp.NewProtocol},
	})
	defer s.Destroy()

	var wq waiter.Queue
	ep, err := s.NewEndpoint(udp.ProtocolNumber, ipv4.ProtocolNumber, &wq)
	if err != nil {
		t.Fatalf("NewEndpoint failed: %v", err)
	}
	conn := gonet.NewUDPConn(&wq, ep)
	defer conn.Close()

	// Mirrors tsnet.Server.ListenPacket's unexported udpPacketConn wrapper struct.
	wrapped := &wrappedPacketConn{PacketConn: conn, tag: "tsnet-inbound"}
	rcv, snd, ok := tuneUDPConnBuffers(wrapped, udpSocketBufferSize)
	if !ok {
		t.Fatalf("expected tuneUDPConnBuffers to unwrap embedded net.PacketConn")
	}
	if rcv != udp.MaxBufferSize || snd != udp.MaxBufferSize {
		t.Fatalf("expected tuned buffers (%d, %d), got (%d, %d)", udp.MaxBufferSize, udp.MaxBufferSize, rcv, snd)
	}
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

	_, _, _ = tuneUDPConnBuffers(osConn, 256<<10)
}
