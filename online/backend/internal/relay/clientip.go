package relay

import (
	"errors"
	"net"
	"net/http"
	"net/netip"
	"strings"
)

// Default trusted reverse proxies: local loopback only. The relay itself only
// listens on loopback; Caddy runs on the same host and connects from loopback.
var defaultTrustedProxyPrefixes = mustParseTrustedProxies([]string{"127.0.0.0/8", "::1/128"})

func parseTrustedProxyCIDR(raw string) (netip.Prefix, error) {
	s := strings.TrimSpace(raw)
	if s == "" || len(s) > 128 {
		return netip.Prefix{}, errors.New("empty or overlong proxy CIDR")
	}
	if strings.Contains(s, "/") {
		p, err := netip.ParsePrefix(s)
		if err != nil || p.Addr().Zone() != "" {
			return netip.Prefix{}, errors.New("invalid CIDR")
		}
		addr, bits := p.Addr(), p.Bits()
		if addr.Is4In6() {
			if bits < 96 {
				return netip.Prefix{}, errors.New("invalid IPv4-mapped CIDR")
			}
			addr = addr.Unmap()
			bits -= 96
			if bits > 32 {
				bits = 32
			}
		}
		return netip.PrefixFrom(addr, bits).Masked(), nil
	}
	addr, err := netip.ParseAddr(s)
	if err != nil || addr.Zone() != "" {
		return netip.Prefix{}, errors.New("invalid IP address")
	}
	addr = addr.Unmap()
	return netip.PrefixFrom(addr, addr.BitLen()), nil
}

func parseTrustedProxies(cidrs []string) ([]netip.Prefix, error) {
	out := make([]netip.Prefix, 0, len(cidrs))
	for _, raw := range cidrs {
		p, err := parseTrustedProxyCIDR(raw)
		if err != nil {
			return nil, err
		}
		out = append(out, p)
	}
	return out, nil
}

func mustParseTrustedProxies(cidrs []string) []netip.Prefix {
	p, err := parseTrustedProxies(cidrs)
	if err != nil {
		panic(err)
	}
	return p
}

// parseIPEndpoint parses a bare IP, bracketed IPv6, or host:port endpoint and
// returns a canonical unmapped netip.Addr. Zones and malformed values fail.
func parseIPEndpoint(raw string) (netip.Addr, bool) {
	s := strings.TrimSpace(raw)
	if s == "" || len(s) > 128 {
		return netip.Addr{}, false
	}
	if strings.HasPrefix(s, "[") && strings.HasSuffix(s, "]") {
		s = s[1 : len(s)-1]
	} else if host, _, err := net.SplitHostPort(s); err == nil {
		s = host
	}
	addr, err := netip.ParseAddr(s)
	if err != nil || addr.Zone() != "" {
		return netip.Addr{}, false
	}
	return addr.Unmap(), true
}

func isTrustedProxy(addr netip.Addr, trusted []netip.Prefix) bool {
	addr = addr.Unmap()
	for _, p := range trusted {
		if p.Contains(addr) {
			return true
		}
	}
	return false
}

// clientIPWithTrust resolves the client address used for rate limits and IP
// observations. Forwarded headers are consulted ONLY when the direct TCP peer
// is one of the configured trusted proxies (default loopback). It reads
// X-Forwarded-For from right to left, skipping trusted proxy hops, and uses the
// first untrusted address. Malformed/overlong chains are ignored and the direct
// peer is used, so a client-supplied X-Forwarded-For cannot spoof an IP when
// the direct peer is untrusted (or when Caddy overwrites it as configured).
func clientIPWithTrust(r *http.Request, trusted []netip.Prefix) string {
	remote, ok := parseIPEndpoint(r.RemoteAddr)
	if !ok {
		return "unknown"
	}
	if !isTrustedProxy(remote, trusted) {
		return remote.String()
	}
	vals := r.Header.Values("X-Forwarded-For")
	if len(vals) == 0 {
		return remote.String()
	}
	joined := strings.Join(vals, ",")
	if len(joined) > 2048 {
		return remote.String()
	}
	parts := strings.Split(joined, ",")
	if len(parts) > 32 {
		return remote.String()
	}
	addrs := make([]netip.Addr, 0, len(parts))
	for _, part := range parts {
		addr, ok := parseIPEndpoint(part)
		if !ok {
			return remote.String()
		}
		addrs = append(addrs, addr)
	}
	for i := len(addrs) - 1; i >= 0; i-- {
		if !isTrustedProxy(addrs[i], trusted) {
			return addrs[i].String()
		}
	}
	return addrs[0].String()
}

// clientIP uses the default loopback trust policy. App handlers use
// (*App).clientIP so TRUST_PROXY_CIDRS is honored.
func clientIP(r *http.Request) string {
	return clientIPWithTrust(r, defaultTrustedProxyPrefixes)
}

func (a *App) clientIP(r *http.Request) string {
	return clientIPWithTrust(r, a.trustedProxies)
}
