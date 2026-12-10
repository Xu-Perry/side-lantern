//go:build windows

package main

import (
	"net"
	"syscall"
	"unsafe"
)

// disableUDPConnReset disables Windows SIO_UDP_CONNRESET on a UDP socket so ICMP
// Port Unreachable from a closed local peer does not surface as WSAECONNRESET on ReadFromUDP.
func disableUDPConnReset(conn *net.UDPConn) {
	if conn == nil {
		return
	}
	rawConn, err := conn.SyscallConn()
	if err != nil {
		return
	}
	const sioUDPConnReset = syscall.IOC_IN | syscall.IOC_VENDOR | 12
	var flag uint32 = 0
	var bytesReturned uint32
	_ = rawConn.Control(func(fd uintptr) {
		_ = syscall.WSAIoctl(
			syscall.Handle(fd),
			sioUDPConnReset,
			(*byte)(unsafe.Pointer(&flag)),
			uint32(unsafe.Sizeof(flag)),
			nil,
			0,
			&bytesReturned,
			nil,
			0,
		)
	})
}
