package main

import (
	"bytes"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
	"time"
)

func TestMailboxBodyCap(t *testing.T) {
	s := &server{cfg: Config{Guard: defaultGuard()}}
	for _, tc := range []struct {
		name string
		n    int
		ok   bool
	}{{"at cap", maxMailboxBody, true}, {"over cap", maxMailboxBody + 1, false}} {
		r := httptest.NewRequest(http.MethodPost, "/", bytes.NewReader(bytes.Repeat([]byte{'x'}, tc.n)))
		w := httptest.NewRecorder()
		body, ok := s.readBody(&req{r: r, w: w}, maxMailboxBody)
		if ok != tc.ok || (ok && len(body) != tc.n) {
			t.Errorf("%s: ok=%v body=%d status=%d", tc.name, ok, len(body), w.Code)
		}
	}
}

func TestMaxRoomsEvictsOldestUnpairedOnly(t *testing.T) {
	now := time.Unix(100, 0)
	old := newRoom(strings.Repeat("a", 32), now)
	old.devices[strings.Repeat("1", 32)] = &device{}
	paired := newRoom(strings.Repeat("b", 32), now.Add(time.Second))
	paired.devices[strings.Repeat("2", 32)] = &device{}
	paired.devices[strings.Repeat("3", 32)] = &device{}
	s := &server{rooms: map[string]*room{old.id: old, paired.id: paired}}
	s.mu.Lock()
	victim := s.oldestUnpairedRoomLocked()
	s.dropRoomLocked(victim)
	s.mu.Unlock()
	if victim != old || s.rooms[old.id] != nil || s.rooms[paired.id] == nil {
		t.Fatalf("evicted room = %v, rooms = %v", victim, s.rooms)
	}
	if victim := (&server{rooms: map[string]*room{paired.id: paired}}).oldestUnpairedRoomLocked(); victim != nil {
		t.Fatalf("paired room selected for eviction: %v", victim.id)
	}
}

func TestRoomCreationIPKeyUsesIPv6Slash56(t *testing.T) {
	a := netip.MustParseAddr("2001:db8:1234:5600::1")
	b := netip.MustParseAddr("2001:db8:1234:56ff::2")
	c := netip.MustParseAddr("2001:db8:1234:5700::1")
	if ipKey(a) != ipKey(b) || ipKey(a) == ipKey(c) {
		t.Fatalf("slash-56 buckets: %q %q %q", ipKey(a), ipKey(b), ipKey(c))
	}
	if got := ipKey(netip.MustParseAddr("::ffff:192.0.2.1")); got != "192.0.2.1" {
		t.Fatalf("mapped IPv4 key = %q", got)
	}
}

func TestLoopbackPublicProxyWarning(t *testing.T) {
	var out bytes.Buffer
	l := log.New(&out, "", 0)
	warnLoopbackPublicProxy(Config{Profile: "public", Listen: "127.0.0.1:8768"}, l)
	if !strings.Contains(out.String(), "WARNING") || !strings.Contains(out.String(), "trusted-proxy") {
		t.Fatalf("missing warning: %q", out.String())
	}
	for _, cfg := range []Config{
		{Profile: "public", Listen: "127.0.0.1:8768", TrustedProxy: []netip.Prefix{netip.MustParsePrefix("10.0.0.0/8")}},
		{Profile: "public", Listen: "0.0.0.0:8768"},
		{Profile: "private", Listen: "127.0.0.1:8768"},
	} {
		out.Reset()
		warnLoopbackPublicProxy(cfg, l)
		if out.Len() != 0 {
			t.Errorf("unexpected warning for %+v: %q", cfg, out.String())
		}
	}
}

func TestMaxRoomsFlag(t *testing.T) {
	var errOut bytes.Buffer
	c, _, err := parseConfig([]string{"-profile", "public", "-max-rooms", "7"}, &errOut)
	if err != nil || c.Guard.MaxRooms != 7 {
		t.Fatalf("max rooms override: %d %v", c.Guard.MaxRooms, err)
	}
	if _, _, err := parseConfig([]string{"-profile", "public", "-max-rooms", "0"}, io.Discard); err == nil {
		t.Fatal("accepted zero max rooms")
	}
}
