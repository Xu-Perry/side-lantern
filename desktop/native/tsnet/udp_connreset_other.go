//go:build !windows

package main

import "net"

func disableUDPConnReset(_ *net.UDPConn) {}
