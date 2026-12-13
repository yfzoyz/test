package geoip

import (
	"net"
	"testing"
)

// The embedded database must resolve well-known IPs to country codes;
// this guards against shipping the 5-byte placeholder geoip.db again.
func TestLookupCountry(t *testing.T) {
	for ip, want := range map[string]string{
		"8.8.8.8":         "us",
		"114.114.114.114": "cn",
	} {
		got, err := Lookup(net.ParseIP(ip))
		if err != nil {
			t.Fatalf("Lookup(%s): %v", ip, err)
		}
		if got != want {
			t.Fatalf("Lookup(%s) = %q, want %q", ip, got, want)
		}
	}
}
