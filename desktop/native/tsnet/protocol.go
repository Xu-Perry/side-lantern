package main

import (
	"fmt"
	"strings"
)

// Command represents one NDJSON control message read from stdin.
type Command struct {
	Type     string `json:"type"`
	StateDir string `json:"stateDir,omitempty"`
	Hostname string `json:"hostname,omitempty"`
	BasePort int    `json:"basePort,omitempty"`
}

// Event represents one NDJSON notification written to stdout.
type Event struct {
	Type           string `json:"type"`
	Phase          string `json:"phase,omitempty"`
	IP             string `json:"ip,omitempty"`
	DNSName        string `json:"dnsName,omitempty"`
	Hostname       string `json:"hostname,omitempty"`
	ConnectionMode string `json:"connectionMode,omitempty"`
	URL            string `json:"url,omitempty"`
	Message        string `json:"message,omitempty"`
}

// PortSpec lists the whitelisted GameStream TCP and UDP ports derived from basePort.
type PortSpec struct {
	TCP []int
	UDP []int
}

// AllowedPorts computes the strict 6-port GameStream whitelist for the given base port.
// Management port (base + 1) is never exposed.
func AllowedPorts(basePort int) (PortSpec, error) {
	if basePort < 1024 || basePort > 65000 {
		return PortSpec{}, fmt.Errorf("basePort %d out of valid range [1024, 65000]", basePort)
	}
	return PortSpec{
		TCP: []int{basePort - 5, basePort, basePort + 21},
		UDP: []int{basePort + 9, basePort + 10, basePort + 11},
	}, nil
}

// SanitizeHostname normalizes a host name into a valid RFC-1123 Tailscale machine label.
func SanitizeHostname(raw string) string {
	lower := strings.ToLower(strings.TrimSpace(raw))
	var b strings.Builder
	lastHyphen := false
	for _, r := range lower {
		isAlnum := (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9')
		if isAlnum {
			b.WriteRune(r)
			lastHyphen = false
		} else if !lastHyphen && b.Len() > 0 {
			b.WriteByte('-')
			lastHyphen = true
		}
		if b.Len() >= 63 {
			break
		}
	}
	cleaned := strings.Trim(b.String(), "-")
	if cleaned == "" {
		return "sidelantern-mac"
	}
	return cleaned
}
