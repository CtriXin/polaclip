package main

import (
	"bytes"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"reflect"
	"strings"
	"testing"
	"time"

	"polaclip-relay/internal/v3proto"
)

func TestMailboxBodyCap(t *testing.T) {
	s := &server{cfg: Config{Guard: defaultGuard(), Limits: Limits{MaxDevicesPerRoom: 1}}}
	cap := s.maxMailboxBody()
	for _, tc := range []struct {
		name string
		n    int
		ok   bool
	}{{"at cap", int(cap), true}, {"over cap", int(cap) + 1, false}} {
		r := httptest.NewRequest(http.MethodPost, "/", bytes.NewReader(bytes.Repeat([]byte{'x'}, tc.n)))
		w := httptest.NewRecorder()
		body, ok := s.readBody(&req{r: r, w: w}, cap)
		if ok != tc.ok || (ok && len(body) != tc.n) {
			t.Errorf("%s: ok=%v body=%d status=%d", tc.name, ok, len(body), w.Code)
		}
	}
}

func TestMailboxSingleCiphertextCap16KiB(t *testing.T) {
	e := newEnv(t, nil)
	owner, _ := mustOwner(e)
	m := v3proto.MailboxMsg{V: v3proto.Version, Kind: "roster", RoomID: owner.room, DeviceID: owner.id, KeyEpoch: 1, RosterRev: 2, Nonce: v3proto.B64u(make([]byte, 12))}
	m.Ciphertext = v3proto.B64u(make([]byte, v3proto.MaxMailboxCiphertext))
	if err := m.Validate(); err != nil {
		t.Fatalf("16 KiB ciphertext rejected: %v", err)
	}
	if r := owner.ownerPost("mailbox", mailboxPostBody{Messages: []v3proto.MailboxMsg{m}}); r.code != http.StatusOK {
		t.Fatalf("at cap: %d %s", r.code, r.body)
	}
	m.RosterRev++
	m.Ciphertext = v3proto.B64u(make([]byte, v3proto.MaxMailboxCiphertext+1))
	if err := m.Validate(); err == nil {
		t.Fatal("16 KiB + 1 byte ciphertext accepted")
	}
	if r := owner.ownerPost("mailbox", mailboxPostBody{Messages: []v3proto.MailboxMsg{m}}); r.code != http.StatusConflict || r.errCode() != "conflict" {
		t.Fatalf("over ciphertext cap: %d %s", r.code, r.body)
	}
}

func TestMailboxBodyLimitScalesWithMaxDevices(t *testing.T) {
	for _, tc := range []struct {
		name                 string
		devices, guard, want int64
	}{
		{"private", 24, defaultGuard().MaxBody, (4 + 24*24) << 10},
		{"public", 6, defaultGuard().MaxBody, (4 + 6*24) << 10},
		{"guard below minimum", 24, 12 << 10, 12 << 10},
	} {
		t.Run(tc.name, func(t *testing.T) {
			e := newEnv(t, func(c *Config) {
				c.Limits.MaxDevicesPerRoom = tc.devices
				c.Guard.MaxBody = tc.guard
			})
			owner, _ := mustOwner(e)
			if got := e.s.maxMailboxBody(); got != tc.want {
				t.Fatalf("body limit=%d want %d", got, tc.want)
			}
			if r := owner.ownerPost("mailbox", bytes.Repeat([]byte{' '}, int(tc.want)+1)); r.code != http.StatusRequestEntityTooLarge {
				t.Fatalf("oversized post: %d %s", r.code, r.body)
			}
		})
	}
}

func TestPrivateProfile24DevicesKickAndRoster(t *testing.T) {
	e := newEnv(t, nil)
	if e.cfg.Profile != "private" || e.cfg.Limits.MaxDevicesPerRoom != 24 {
		t.Fatalf("unexpected profile or device cap: %s %d", e.cfg.Profile, e.cfg.Limits.MaxDevicesPerRoom)
	}
	owner, _ := mustOwner(e)
	devices := []*dev{owner}
	for len(devices) < 24 {
		devices = append(devices, owner.mustEnroll(t))
	}
	buildBatch := func(recipients []*dev, kind string, epoch uint32, rev uint64, secret string) ([]v3proto.RosterEntry, []v3proto.MailboxMsg) {
		roster := make([]v3proto.RosterEntry, 0, len(recipients))
		for _, recipient := range recipients {
			role := "member"
			if recipient == owner {
				role = "owner"
			}
			roster = append(roster, v3proto.RosterEntry{DeviceID: recipient.id, Name: "Test " + role, Platform: "macos", Role: role})
		}
		plain := mustJSON(v3proto.MailboxPlain{V: v3proto.Version, Kind: kind, KeyEpoch: epoch, RosterRev: rev,
			GroupSecret: secret, Roster: roster, IssuedBy: owner.id, Ts: e.clk.Now().Unix()})
		messages := make([]v3proto.MailboxMsg, 0, len(recipients))
		for _, recipient := range recipients {
			msg := v3proto.MailboxMsg{V: v3proto.Version, Kind: kind, RoomID: owner.room, DeviceID: recipient.id, KeyEpoch: epoch, RosterRev: rev}
			if err := msg.Seal(recipient.keys.Wrap, rnd(12), plain); err != nil {
				t.Fatal(err)
			}
			messages = append(messages, msg)
		}
		return roster, messages
	}
	check := func(recipients []*dev, want []v3proto.RosterEntry, kind string, epoch uint32, rev uint64, secret string) {
		t.Helper()
		for _, recipient := range recipients {
			r := recipient.get("mailbox", "")
			if r.code != http.StatusOK {
				t.Fatalf("%s GET mailbox: %d %s", kind, r.code, r.body)
			}
			var box struct {
				Messages  []v3proto.MailboxMsg
				Epoch     uint32
				RosterRev uint64 `json:"roster_rev"`
			}
			r.json(t, &box)
			if len(box.Messages) != 1 || box.Epoch != epoch || box.RosterRev != rev {
				t.Fatalf("%s mailbox count=%d epoch=%d rev=%d", kind, len(box.Messages), box.Epoch, box.RosterRev)
			}
			msg := &box.Messages[0]
			if msg.Kind != kind || msg.RoomID != owner.room || msg.DeviceID != recipient.id || msg.KeyEpoch != epoch || msg.RosterRev != rev {
				t.Fatalf("invalid mailbox header for %s", recipient.id)
			}
			raw, err := msg.Open(recipient.keys.Wrap)
			if err != nil {
				t.Fatal(err)
			}
			plain, err := v3proto.CheckMailboxPlain(msg, raw, owner.id, recipient.id)
			if err != nil || !reflect.DeepEqual(plain.Roster, want) || plain.GroupSecret != secret {
				t.Fatalf("%s decrypted roster/secret mismatch: %v", kind, err)
			}
		}
	}

	roster, batch := buildBatch(devices, "roster", 1, 2, "")
	if body := mustJSON(mailboxPostBody{Messages: batch}); len(body) <= 16<<10 {
		t.Fatalf("fixture does not exercise the old body cap: %d bytes", len(body))
	}
	if r := owner.ownerPost("mailbox", mailboxPostBody{Messages: batch}); r.code != http.StatusOK {
		t.Fatalf("POST roster: %d %s", r.code, r.body)
	}
	check(devices, roster, "roster", 1, 2, "")

	kicked := devices[len(devices)-1]
	survivors := devices[:len(devices)-1]
	secret := v3proto.B64u(rnd(32))
	roster, batch = buildBatch(survivors, "rekey", 2, 3, secret)
	if r := owner.ownerPost("devices/kick", rotateBody{DeviceID: kicked.id, NextEpoch: 2, Mailbox: batch}); r.code != http.StatusOK {
		t.Fatalf("POST kick: %d %s", r.code, r.body)
	}
	if r := kicked.get("mailbox", ""); r.code != http.StatusForbidden || r.errCode() != "revoked" {
		t.Fatalf("kicked member GET mailbox: %d %s", r.code, r.body)
	}
	check(survivors, roster, "rekey", 2, 3, secret)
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
