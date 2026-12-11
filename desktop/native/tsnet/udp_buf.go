package main

import (
	"log"
	"net"
	"reflect"

	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/adapters/gonet"
)

type socketBufferTuner interface {
	SetReadBuffer(bytes int) error
	SetWriteBuffer(bytes int) error
}

// tuneUDPConnBuffers raises both receive and send UDP socket buffers to targetBytes.
// Standard OS sockets (*net.UDPConn) use SetReadBuffer/SetWriteBuffer; gVisor netstack
// sockets (*gonet.UDPConn, including wrapped listeners like *tsnet.udpPacketConn) default
// to a 212 KiB receive buffer which causes heavy burst packet loss on high-bitrate video
// streams, so we raise their underlying tcpip.Endpoint SocketOptions within endpoint limits.
func tuneUDPConnBuffers(conn any, targetBytes int) (rcvBuf int64, sndBuf int64, tuned bool) {
	if conn == nil || targetBytes <= 0 {
		return 0, 0, false
	}

	if osConn, ok := conn.(socketBufferTuner); ok {
		readErr := osConn.SetReadBuffer(targetBytes)
		writeErr := osConn.SetWriteBuffer(targetBytes)
		if readErr == nil {
			rcvBuf = int64(targetBytes)
		}
		if writeErr == nil {
			sndBuf = int64(targetBytes)
		}
		return rcvBuf, sndBuf, readErr == nil && writeErr == nil
	}

	u := unwrapGonetUDPConn(conn)
	if u == nil {
		return 0, 0, false
	}

	ep, ok := extractGonetUDPEndpoint(u)
	if !ok || ep == nil {
		return 0, 0, false
	}

	so := ep.SocketOptions()
	if so == nil {
		return 0, 0, false
	}

	rcvMin, rcvMax := so.ReceiveBufferLimits()
	rcvTarget := clampBufferLimit(int64(targetBytes), rcvMin, rcvMax)
	so.SetReceiveBufferSize(rcvTarget, true)

	sndMin, sndMax := so.SendBufferLimits()
	sndTarget := clampBufferLimit(int64(targetBytes), sndMin, sndMax)
	so.SetSendBufferSize(sndTarget, true)

	return so.GetReceiveBufferSize(), so.GetSendBufferSize(), true
}

func clampBufferLimit(target, minVal, maxVal int64) int64 {
	if minVal > 0 && target < minVal {
		target = minVal
	}
	if maxVal > 0 && target > maxVal {
		target = maxVal
	}
	return target
}

func unwrapGonetUDPConn(conn any) *gonet.UDPConn {
	return unwrapGonetUDPConnDepth(conn, 0)
}

func unwrapGonetUDPConnDepth(conn any, depth int) *gonet.UDPConn {
	if conn == nil || depth > 4 {
		return nil
	}
	if u, ok := conn.(*gonet.UDPConn); ok {
		return u
	}
	if u, ok := conn.(interface{ Unwrap() net.PacketConn }); ok {
		if inner := unwrapGonetUDPConnDepth(u.Unwrap(), depth+1); inner != nil {
			return inner
		}
	}
	if u, ok := conn.(interface{ Unwrap() net.Conn }); ok {
		if inner := unwrapGonetUDPConnDepth(u.Unwrap(), depth+1); inner != nil {
			return inner
		}
	}

	// tsnet.Server.ListenPacket wraps *gonet.UDPConn in an unexported struct
	// (udpPacketConn{net.PacketConn, ln *listener}); inspect embedded PacketConn/Conn fields.
	v := reflect.ValueOf(conn)
	if v.Kind() == reflect.Ptr {
		if v.IsNil() {
			return nil
		}
		v = v.Elem()
	}
	if v.Kind() != reflect.Struct {
		return nil
	}
	for _, name := range []string{"PacketConn", "Conn"} {
		f := v.FieldByName(name)
		if !f.IsValid() || f.Kind() != reflect.Interface || f.IsNil() {
			continue
		}
		var inner any
		if f.CanInterface() {
			inner = f.Interface()
		} else if f.CanAddr() {
			inner = reflect.NewAt(f.Type(), f.Addr().UnsafePointer()).Elem().Interface()
		}
		if found := unwrapGonetUDPConnDepth(inner, depth+1); found != nil {
			return found
		}
	}
	return nil
}

func extractGonetUDPEndpoint(u *gonet.UDPConn) (tcpip.Endpoint, bool) {
	if u == nil {
		return nil, false
	}
	v := reflect.ValueOf(u)
	if v.Kind() != reflect.Ptr || v.IsNil() {
		return nil, false
	}
	elem := v.Elem()
	if elem.Kind() != reflect.Struct {
		return nil, false
	}
	epField := elem.FieldByName("ep")
	if !epField.IsValid() || !epField.CanAddr() {
		return nil, false
	}
	// Read the unexported tcpip.Endpoint field safely via Addr().UnsafePointer() (no uintptr GC hazard).
	epVal := reflect.NewAt(epField.Type(), epField.Addr().UnsafePointer()).Elem()
	if !epVal.IsValid() || epVal.IsNil() {
		return nil, false
	}
	ep, ok := epVal.Interface().(tcpip.Endpoint)
	return ep, ok
}

func logNetstackUDPBufTuning(role string, conn any, targetBytes int) {
	rcv, snd, ok := tuneUDPConnBuffers(conn, targetBytes)
	if unwrapGonetUDPConn(conn) != nil {
		if ok {
			log.Printf("tsnet %s netstack udp buffers tuned: rcv=%d snd=%d", role, rcv, snd)
		} else {
			log.Printf("tsnet %s netstack udp buffer tuning skipped/failed", role)
		}
	}
}
