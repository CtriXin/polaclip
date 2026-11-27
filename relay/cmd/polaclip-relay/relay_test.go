package main

import (
	"bytes"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"polaclip-relay/internal/v3proto"
)

func publicEnv(t *testing.T, mutate func(*Config)) *env {
	return newEnv(t, func(c *Config) {
		c.Profile, c.Rooms, c.Limits, c.AdminToken = "public", "open", profileLimits("public"), nil
		if mutate != nil {
			mutate(c)
		}
	})
}

func TestHealthProfiles(t *testing.T) {
	type health struct {
		OK       bool           `json:"ok"`
		Service  string         `json:"service"`
		Protocol int            `json:"protocol"`
		Ts       int64          `json:"ts"`
		ServerTs int64          `json:"server_ts"`
		Rooms    string         `json:"rooms"`
		Profile  string         `json:"profile"`
		Limits   map[string]int `json:"limits"`
		Features []string       `json:"features"`
	}
	vf := loadSpecVectors(t)
	for _, tc := range []struct {
		name, profile, rooms string
		env                  *env
	}{
		{"private", "private", "token", newEnv(t, nil)},
		{"public", "public", "open", publicEnv(t, nil)},
	} {
		r := tc.env.do("GET", "/api/health", "", nil, nil, nil)
		var h health
		r.json(t, &h)
		if r.code != 200 || !h.OK || h.Service != "polaclip-relay" || h.Protocol != 3 || h.Profile != tc.profile || h.Rooms != tc.rooms ||
			h.Ts != tc.env.clk.Now().Unix() || h.ServerTs != h.Ts || len(h.Features) != len(healthFeatures) {
			t.Fatalf("%s health: %s", tc.name, r.body)
		}
		want := vf.Cases.Limits.Profiles[tc.profile]
		if len(h.Limits) != 6 {
			t.Fatalf("%s: limits must have exactly 6 fields: %v", tc.name, h.Limits)
		}
		for k, v := range h.Limits {
			if float64(v) != want[k].(float64) {
				t.Fatalf("%s limit %s = %d, vectors.json says %v", tc.name, k, v, want[k])
			}
		}
		if _, leaked := h.Limits["rooms_per_ip_hour"]; leaked {
			t.Fatal("rooms_per_ip_hour must not be published")
		}
	}
}

func TestPublicQuotas(t *testing.T) {
	e := publicEnv(t, nil)
	vf := loadSpecVectors(t)
	l7 := vf.vec("L7")
	l5, _ := strconv.Atoi(vf.vec("L5"))
	l6, _ := strconv.Atoi(vf.vec("L6"))

	// rooms_per_ip_hour: 5 per IP per hour (open rooms, no admin signature)
	var owner *dev
	var g *group
	for i := 0; i < 5; i++ {
		o, gg, r := newOwner(e, nil)
		if r.code != 201 {
			t.Fatalf("room %d: %d %s", i+1, r.code, r.body)
		}
		if i == 0 {
			owner, g = o, gg
		}
	}
	_, _, r := newOwner(e, nil)
	if r.code != 429 || string(r.body) != `{"error":"quota","limit":"rooms_per_ip_hour"}` || r.hdr.Get("Retry-After") == "" {
		t.Fatalf("6th room: %d %s ra=%q", r.code, r.body, r.hdr.Get("Retry-After"))
	}

	// max_devices_per_room = 6 (owner + 5)
	for i := 0; i < 5; i++ {
		owner.mustEnroll(t)
	}
	if _, r := owner.enroll(t); r.code != 429 || string(r.body) != `{"error":"quota","limit":"max_devices_per_room"}` || r.hdr.Get("Retry-After") != "" {
		t.Fatalf("7th device: %d %s", r.code, r.body)
	}
	if r := owner.ownerPost("pair/slots", map[string]any{"sid": v3proto.B64u(rnd(16)), "slot_token_hash": v3proto.B64u(rnd(32)), "expires_in": 120}); r.code != 429 {
		t.Fatalf("pair window on a full room: %d", r.code)
	}

	// size limits: ciphertext decoded length vs max_*_bytes + ENVELOPE_OVERHEAD (L5 / L6)
	if r := owner.clip(owner.rawEnvelope(g, "image", l5)); r.code != 200 {
		t.Fatalf("image at L5: %d %s", r.code, r.body)
	}
	r = owner.clip(owner.rawEnvelope(g, "image", l5+1))
	if r.code != 429 || string(r.body) != l7 || r.hdr.Get("Retry-After") != "" {
		t.Fatalf("image over L5: %d %s", r.code, r.body)
	}
	if r := owner.clip(owner.rawEnvelope(g, "text", l6)); r.code != 200 {
		t.Fatalf("text at L6: %d %s", r.code, r.body)
	}
	if r := owner.clip(owner.rawEnvelope(g, "text", l6+1)); r.code != 429 || string(r.body) != `{"error":"quota","limit":"max_text_bytes"}` {
		t.Fatalf("text over L6: %d %s", r.code, r.body)
	}

	// history_ttl_seconds = 600: expired entries are gone, not hidden
	var hist struct{ Items []map[string]any }
	owner.get("history", "").json(t, &hist)
	if len(hist.Items) != 2 {
		t.Fatalf("history before TTL: %d", len(hist.Items))
	}
	id := hist.Items[0]["id"].(string)
	e.clk.Advance(601 * time.Second)
	owner.get("history", "").json(t, &hist)
	if len(hist.Items) != 0 {
		t.Fatal("history entries survived history_ttl_seconds")
	}
	if r := owner.get("history/"+id+"/raw", ""); r.code != 404 {
		t.Fatalf("expired raw: %d", r.code)
	}
	if r := owner.get("clip", ""); r.code != 204 {
		t.Fatalf("expired GET clip: %d", r.code)
	}

	// max_clips_per_min = 60 (ephemeral / targeted count too; rejected ones don't)
	for i := 0; i < 60; i++ {
		env := owner.envelope(t, g, "text", "", []byte("c"+strconv.Itoa(i)), i%3 == 0, map[bool]int{true: 60}[i%3 == 0], "")
		if r := owner.clip(env); r.code != 200 {
			t.Fatalf("clip %d: %d %s", i+1, r.code, r.body)
		}
	}
	r = owner.clip(owner.envelope(t, g, "text", "", []byte("61"), false, 0, ""))
	if r.code != 429 || string(r.body) != `{"error":"quota","limit":"max_clips_per_min"}` || r.hdr.Get("Retry-After") == "" {
		t.Fatalf("61st clip: %d %s", r.code, r.body)
	}
	e.clk.Advance(61 * time.Second)
	if r := owner.clip(owner.envelope(t, g, "text", "", []byte("later"), false, 0, "")); r.code != 200 {
		t.Fatalf("after window: %d", r.code)
	}

	// rooms_per_ip_hour resets after an hour
	e.clk.Advance(time.Hour)
	if _, _, r := newOwner(e, nil); r.code != 201 {
		t.Fatalf("room after an hour: %d %s", r.code, r.body)
	}
}

func TestBytesPerDayQuota(t *testing.T) {
	e := publicEnv(t, func(c *Config) { c.Limits.MaxBytesPerDay, c.Limits.MaxClipsPerMin = 300000, 0 })
	o, g := mustOwner(e)
	for i := 0; i < 2; i++ {
		if r := o.clip(o.rawEnvelope(g, "text", 140000)); r.code != 200 {
			t.Fatalf("clip %d: %d", i, r.code)
		}
	}
	r := o.clip(o.rawEnvelope(g, "text", 30000))
	if r.code != 429 || string(r.body) != `{"error":"quota","limit":"max_bytes_per_day"}` || r.hdr.Get("Retry-After") == "" {
		t.Fatalf("over daily bytes: %d %s", r.code, r.body)
	}
	if r := o.clip(o.rawEnvelope(g, "text", 1000)); r.code != 200 {
		t.Fatalf("small clip within budget: %d %s", r.code, r.body)
	}
	e.clk.Advance(24*time.Hour + time.Minute)
	if r := o.clip(o.rawEnvelope(g, "text", 140000)); r.code != 200 {
		t.Fatalf("after 24h: %d", r.code)
	}
}

func TestSchemaAndPlaintextRejected(t *testing.T) {
	e := newEnv(t, nil)
	o, g := mustOwner(e)
	good := o.envelope(t, g, "text", "", []byte("x"), false, 0, "")
	var m map[string]any
	_ = json.Unmarshal(good, &m)
	with := func(k string, v any) []byte {
		c := map[string]any{}
		for kk, vv := range m {
			c[kk] = vv
		}
		if v == nil {
			delete(c, k)
		} else {
			c[k] = v
		}
		return mustJSON(c)
	}
	cases := []struct {
		name string
		body []byte
		ct   string
		code int
		err  string
	}{
		{"v2 plaintext text", mustJSON(map[string]any{"kind": "text", "text": "hi"}), "", 422, "e2ee_required"},
		{"v2 plaintext image", mustJSON(map[string]any{"kind": "image", "data_base64": "AAAA", "mime": "image/png"}), "", 422, "e2ee_required"},
		{"v2 otp", mustJSON(map[string]any{"kind": "otp", "text": "123456"}), "", 422, "e2ee_required"},
		{"bare text/plain", []byte("hi"), "text/plain", 422, "e2ee_required"},
		{"bare image/png", []byte("\x89PNG"), "image/png", 422, "e2ee_required"},
		{"form body", []byte("a=b"), "application/x-www-form-urlencoded", 415, "unsupported_media_type"},
		{"dedup_tag (rc1)", with("dedup_tag", "abc"), "", 400, "unknown_field"},
		{"hash (v2)", with("hash", "abc"), "", 400, "unknown_field"},
		{"meta_kind otp", with("meta_kind", "otp"), "", 400, "bad_request"},
		{"meta_kind roster", with("meta_kind", "roster"), "", 400, "bad_request"},
		{"missing nonce", with("nonce", nil), "", 400, "bad_request"},
		{"bad alg", with("alg", "aes-256-gcm"), "", 400, "bad_request"},
		{"padded b64", with("nonce", "AAECAwQFBgcICQoL="), "", 400, "bad_request"},
		{"ephemeral ttl 0", with("ephemeral", true), "", 400, "bad_request"},
		{"wrong room", with("room_id", rndHex()), "", 400, "bad_request"},
		{"sender mismatch", with("sender_device_id", rndHex()), "", 403, "sender_mismatch"},
		{"not json", []byte("{"), "", 400, "bad_request"},
	}
	for _, c := range cases {
		hdr := map[string]string{}
		if c.ct != "" {
			hdr["Content-Type"] = c.ct
		}
		r := e.do("POST", o.api("clip"), "", c.body, o.creds(), hdr)
		if r.code != c.code || r.errCode() != c.err {
			t.Errorf("%s: got %d %s, want %d %s", c.name, r.code, r.body, c.code, c.err)
		}
	}
	// Strict schemas on control bodies too.
	if r := o.ownerPost("devices/enroll", map[string]any{"device_id": rndHex(), "relay_auth_key": v3proto.B64u(rnd(32)),
		"created_at": "x", "role": "owner"}); r.code != 400 || r.errCode() != "unknown_field" {
		t.Errorf("enroll with role: %d %s", r.code, r.body)
	}
	if r := o.clip(good); r.code != 200 {
		t.Fatalf("good clip: %d %s", r.code, r.body)
	}
}

func TestAuthRules(t *testing.T) {
	e := newEnv(t, nil)
	o, _ := mustOwner(e)
	m := o.mustEnroll(t)
	// v2 static credentials are not credentials any more.
	for _, hdr := range []map[string]string{{"Authorization": "Bearer 0123456789abcdef0123"}, {"X-Token": "0123456789abcdef0123"}} {
		if r := e.do("GET", o.api("devices"), "", nil, nil, hdr); r.code != 401 {
			t.Errorf("v2 header %v: %d", hdr, r.code)
		}
	}
	if r := e.do("GET", o.api("devices"), "token=0123456789abcdef0123", nil, nil, nil); r.code != 401 {
		t.Errorf("?token=: %d", r.code)
	}
	// unknown room / unknown device / bad signature are indistinguishable (401 auth)
	stranger := newDev(e, o.room)
	if r := stranger.get("devices", ""); r.code != 401 || r.errCode() != "auth" {
		t.Errorf("unknown device: %d %s", r.code, r.body)
	}
	bad := &v3proto.ClientCreds{DeviceID: m.id, DevKey: rnd(32)}
	if r := e.do("GET", m.api("devices"), "", nil, bad, nil); r.code != 401 {
		t.Errorf("bad sig: %d", r.code)
	}
	// ±60 s skew → 401 stale_ts + X-Pola-Server-Ts
	req, _ := http.NewRequest("GET", e.hs.URL+m.api("devices"), nil)
	m.creds().SignRequest(req, m.api("devices"), nil, e.clk.Now().Unix()-61, rnd(16))
	res, _ := e.hs.Client().Do(req)
	b, _ := io.ReadAll(res.Body)
	res.Body.Close()
	if res.StatusCode != 401 || !bytes.Contains(b, []byte("stale_ts")) || res.Header.Get(v3proto.HdrServerTs) != strconv.FormatInt(e.clk.Now().Unix(), 10) {
		t.Errorf("skew: %d %s %q", res.StatusCode, b, res.Header.Get(v3proto.HdrServerTs))
	}
	// nonce replay within 120 s → 401
	nonce := rnd(16)
	send := func() int {
		req, _ := http.NewRequest("GET", e.hs.URL+m.api("devices"), nil)
		m.creds().SignRequest(req, m.api("devices"), nil, e.clk.Now().Unix(), nonce)
		res, _ := e.hs.Client().Do(req)
		res.Body.Close()
		return res.StatusCode
	}
	if a, b := send(), send(); a != 200 || b != 401 {
		t.Errorf("replay: first %d second %d", a, b)
	}
	// signature covers the raw query
	req, _ = http.NewRequest("GET", e.hs.URL+m.api("history")+"?a=1", nil)
	req.URL.RawQuery = "a=1"
	m.creds().SignRequest(req, m.api("history"), nil, e.clk.Now().Unix(), rnd(16))
	req.URL.RawQuery = "a=2"
	if res, _ := e.hs.Client().Do(req); res.StatusCode != 401 {
		t.Errorf("tampered query: %d", res.StatusCode)
	}
	// member cannot perform owner operations
	if r := m.ownerPostAs(o, "devices/enroll", map[string]string{"device_id": rndHex(), "relay_auth_key": v3proto.B64u(rnd(32)), "created_at": "x"}); r.code != 403 || r.errCode() != "owner_required" {
		t.Errorf("member enroll: %d %s", r.code, r.body)
	}
	if r := o.post("devices/enroll", map[string]string{"device_id": rndHex(), "relay_auth_key": v3proto.B64u(rnd(32)), "created_at": "x"}); r.code != 403 {
		t.Errorf("owner op without owner sig: %d", r.code)
	}
	// N1: withdrawn rc2 routes and v2 routes → 404
	for _, p := range []string{"devices/role", "owner/rotate", "registry", "pair/exchange", "health"} {
		for _, method := range []string{"GET", "POST", "PUT"} {
			var body []byte
			if method != "GET" {
				body = []byte("{}")
			}
			if r := e.do(method, o.api(p), "", body, o.ownerCreds(), nil); r.code != 404 && r.code != 405 {
				t.Errorf("%s %s: %d", method, p, r.code)
			}
		}
	}
	if r := e.do("GET", "/", "", nil, nil, nil); r.code != 404 {
		t.Errorf("GET / must not serve a web page: %d", r.code)
	}
	// duplicate room/init → 409
	body := mustJSON(map[string]any{"owner_auth": v3proto.B64u(o.ownerKey), "device": map[string]string{"device_id": o.id,
		"relay_auth_key": v3proto.B64u(o.keys.RelayAuth)}, "epoch": 1})
	c := o.creds()
	c.AdminKey = e.admin
	if r := e.do("POST", o.api("room/init"), "", body, c, nil); r.code != 409 || r.errCode() != "exists" {
		t.Errorf("duplicate init: %d %s", r.code, r.body)
	}
}

func TestAdminCloseRoom(t *testing.T) {
	e := newEnv(t, nil)
	o, _ := mustOwner(e)
	sse := o.events(t, "", "")
	sse.next(t, "ready")
	path := "/admin/rooms/" + o.room
	admin := &v3proto.ClientCreds{AdminKey: e.admin}
	// non-loopback peers and proxied requests see 404, signature or not
	for _, tc := range []struct {
		remote string
		hdr    string
	}{{"203.0.113.9:5555", ""}, {"[2001:db8::1]:5555", ""}, {"127.0.0.1:5555", "X-Forwarded-For"}, {"127.0.0.1:5555", "Forwarded"}, {"127.0.0.1:5555", "X-Real-IP"}} {
		req := httptest.NewRequest("DELETE", path, nil)
		req.RemoteAddr = tc.remote
		if tc.hdr != "" {
			req.Header.Set(tc.hdr, "198.51.100.1")
		}
		admin.SignRequest(req, path, nil, e.clk.Now().Unix(), rnd(16))
		rec := httptest.NewRecorder()
		e.s.handler().ServeHTTP(rec, req)
		if rec.Code != 404 {
			t.Errorf("admin from %s %s: %d", tc.remote, tc.hdr, rec.Code)
		}
	}
	if r := e.do("DELETE", path, "", nil, nil, nil); r.code != 403 || r.errCode() != "admin_required" {
		t.Fatalf("unsigned admin: %d %s", r.code, r.body)
	}
	if r := e.do("DELETE", path, "", nil, &v3proto.ClientCreds{AdminKey: rnd(32)}, nil); r.code != 403 {
		t.Fatalf("wrong admin key: %d", r.code)
	}
	if r := e.do("DELETE", "/admin/rooms/"+rndHex(), "", nil, admin, nil); r.code != 404 || r.errCode() != "no_room" {
		t.Fatalf("unknown room: %d %s", r.code, r.body)
	}
	r := e.do("DELETE", path, "", nil, admin, nil)
	if r.code != 200 || string(r.body) != `{"closed":true,"room_id":"`+o.room+`"}` {
		t.Fatalf("close: %d %s", r.code, r.body)
	}
	var rv map[string]string
	_ = json.Unmarshal(sse.next(t, "revoked").data, &rv)
	if rv["reason"] != "closed" || len(rv) != 1 {
		t.Fatalf("revoked: %v", rv)
	}
	sse.waitClosed(t)
	if r := o.get("devices", ""); r.code != 401 {
		t.Fatalf("closed room must look unknown: %d", r.code)
	}
	// POST …/close alias on another room
	o2, _ := mustOwner(e)
	if r := e.do("POST", "/admin/rooms/"+o2.room+"/close", "", nil, admin, nil); r.code != 200 {
		t.Fatalf("close alias: %d %s", r.code, r.body)
	}
	// -admin-listen handler serves only /admin/
	rec := httptest.NewRecorder()
	req := httptest.NewRequest("GET", "/api/health", nil)
	req.RemoteAddr = "127.0.0.1:1"
	e.s.adminHandler().ServeHTTP(rec, req)
	if rec.Code != 404 {
		t.Fatalf("admin listener serves health: %d", rec.Code)
	}
	// open mode without an admin token: route not mounted
	p := publicEnv(t, nil)
	if r := p.do("DELETE", path, "", nil, admin, nil); r.code != 404 {
		t.Fatalf("admin without token file: %d", r.code)
	}
}

func TestUnpairedRoomGC(t *testing.T) {
	e := newEnv(t, nil)
	lonely, _ := mustOwner(e)
	paired, _ := mustOwner(e)
	member := paired.mustEnroll(t)
	e.clk.Advance(24*time.Hour - time.Second)
	e.s.gc()
	if r := lonely.get("devices", ""); r.code != 200 {
		t.Fatalf("collected too early: %d", r.code)
	}
	e.clk.Advance(2 * time.Second)
	e.s.gc()
	if r := lonely.get("devices", ""); r.code != 401 {
		t.Fatalf("unpaired room survived 24h: %d", r.code)
	}
	if r := member.get("devices", ""); r.code != 200 {
		t.Fatalf("paired room collected: %d", r.code)
	}
	e.restart()
	if r := lonely.get("devices", ""); r.code != 401 {
		t.Fatal("collected room came back after restart")
	}
	if r := member.get("devices", ""); r.code != 200 {
		t.Fatal("paired room lost on restart")
	}
	// 90 days idle
	e.clk.Advance(91 * 24 * time.Hour)
	e.s.gc()
	if r := member.get("devices", ""); r.code != 401 {
		t.Fatal("idle room survived 90 days")
	}
}

// TestSpecVectorsOverHTTP drives the relay with the exact §14 R10–R13 / E8 /
// R3 bytes from spec/v3/vectors.json, with and without -base-path.
func TestSpecVectorsOverHTTP(t *testing.T) {
	vf := loadSpecVectors(t)
	in := vf.Inputs
	for _, base := range []string{"", "/polaclip"} {
		e := newEnv(t, func(c *Config) {
			c.AdminToken, _ = hex.DecodeString(in.AdminTokenHex)
			c.BasePath = base
		})
		e.clk = &fakeClock{t: time.Unix(in.Ts, 0)}
		e.restart()
		send := func(path, body, sig, admin string) resp {
			req, _ := http.NewRequest("POST", e.hs.URL+base+path, strings.NewReader(body))
			req.Header.Set("Content-Type", "application/json")
			req.Header.Set("X-Pola-Ver", "3")
			req.Header.Set("X-Pola-Device", in.DeviceID)
			req.Header.Set("X-Pola-Ts", strconv.FormatInt(in.Ts, 10))
			req.Header.Set("X-Pola-Nonce", v3proto.B64u(mustHexT(t, in.RequestNonceHex)))
			req.Header.Set("X-Pola-Sig", sig)
			if admin != "" {
				req.Header.Set("X-Pola-Admin-Sig", admin)
			}
			res, err := e.hs.Client().Do(req)
			if err != nil {
				t.Fatal(err)
			}
			b, _ := io.ReadAll(res.Body)
			res.Body.Close()
			return resp{res.StatusCode, b, res.Header}
		}
		initPath := "/r/" + in.RoomID + "/api/room/init"
		if r := send(initPath, vf.vec("R10"), vf.vec("R11"), vf.vec("R13")); r.code != 201 {
			t.Fatalf("base %q: R10/R11/R13 room/init: %d %s", base, r.code, r.body)
		}
		e.restart() // R3 reuses the same nonce; a restart clears the in-memory nonce cache
		if r := send(vf.vec("R9"), vf.vec("E8"), vf.vec("R3"), ""); r.code != 200 {
			t.Fatalf("base %q: E8 with R3: %d %s", base, r.code, r.body)
		}
		if base != "" {
			if r := e.do("GET", "/api/health", "", nil, nil, nil); r.code != 200 {
				t.Fatal("health under base path")
			}
			res, _ := e.hs.Client().Get(e.hs.URL + "/api/health")
			if res.StatusCode != 404 {
				t.Fatalf("unprefixed path with -base-path: %d", res.StatusCode)
			}
			res.Body.Close()
		}
	}
}

func TestConfigProfiles(t *testing.T) {
	dir := t.TempDir()
	tok := filepath.Join(dir, "admin.token")
	_ = os.WriteFile(tok, []byte(v3proto.B64u(rnd(32))), 0o600)
	loose := filepath.Join(dir, "loose.token")
	_ = os.WriteFile(loose, []byte(v3proto.B64u(rnd(32))), 0o644)
	parse := func(args ...string) (Config, error) {
		c, _, err := parseConfig(args, io.Discard)
		return c, err
	}
	if _, err := parse(); err == nil || !strings.Contains(err.Error(), "admin-token-file") {
		t.Fatalf("no-flag start must be private+token and demand an admin token: %v", err)
	}
	c, err := parse("-admin-token-file", tok)
	if err != nil || c.Profile != "private" || c.Rooms != "token" || c.Listen != "127.0.0.1:8768" || c.Limits != profileLimits("private") {
		t.Fatalf("private defaults: %+v %v", c, err)
	}
	if _, err := parse("-admin-token-file", loose); err == nil {
		t.Fatal("0644 admin token accepted")
	}
	c, err = parse("--profile", "public")
	if err != nil || c.Rooms != "open" || c.Limits != profileLimits("public") || c.AdminToken != nil {
		t.Fatalf("public defaults: %+v %v", c, err)
	}
	if _, err := parse("-profile", "public", "-rooms", "token"); err == nil {
		t.Fatal("public + token without admin token accepted")
	}
	c, err = parse("-profile", "public", "-max-image-bytes", "1000", "-max-devices", "3", "-history-ttl", "60", "-max-clips-per-min", "0")
	if err != nil || c.Limits.MaxImageBytes != 1000 || c.Limits.MaxDevicesPerRoom != 3 || c.Limits.HistoryTTLSeconds != 60 || c.Limits.MaxClipsPerMin != 0 {
		t.Fatalf("overrides: %+v %v", c.Limits, err)
	}
	for _, bad := range [][]string{{"-profile", "public", "-max-text-bytes", "0"}, {"-profile", "public", "-max-image-bytes", "12574721"},
		{"-profile", "weird"}, {"-profile", "public", "-rooms", "maybe"}, {"-profile", "public", "-admin-listen", "0.0.0.0:9"},
		{"-profile", "public", "-base-path", "polaclip"}} {
		if _, err := parse(bad...); err == nil {
			t.Errorf("accepted %v", bad)
		}
	}
	c, err = parse("-profile", "public", "-base-path", "/polaclip/")
	if err != nil || c.BasePath != "/polaclip" {
		t.Fatalf("base path normalisation: %q %v", c.BasePath, err)
	}
}

// ---------------------------------------------------------------- vectors.json access

type specVectors struct {
	Inputs struct {
		RoomID          string `json:"room_id"`
		DeviceID        string `json:"device_id"`
		Ts              int64  `json:"ts"`
		RequestNonceHex string `json:"request_nonce_hex"`
		AdminTokenHex   string `json:"admin_token_hex"`
	} `json:"inputs"`
	Vectors []struct{ ID, Value string } `json:"vectors"`
	Cases   struct {
		Limits struct {
			Profiles map[string]map[string]any `json:"profiles"`
		} `json:"limits"`
	} `json:"cases"`
}

func (v *specVectors) vec(id string) string {
	for _, x := range v.Vectors {
		if x.ID == id {
			return x.Value
		}
	}
	panic("no vector " + id)
}

func loadSpecVectors(t *testing.T) *specVectors {
	t.Helper()
	b, err := os.ReadFile("../../../spec/v3/vectors.json")
	if err != nil {
		t.Fatal(err)
	}
	var v specVectors
	if err := json.Unmarshal(b, &v); err != nil {
		t.Fatal(err)
	}
	return &v
}

func mustHexT(t *testing.T, s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

// TestMailboxExpired: a member that stays offline past the 30-day mailbox
// retention after a rotation gets 410 mailbox_expired (§6.5).
func TestMailboxExpired(t *testing.T) {
	e := newEnv(t, nil)
	o, _ := mustOwner(e)
	m1, m2 := o.mustEnroll(t), o.mustEnroll(t)
	msg := v3proto.MailboxMsg{V: 3, Kind: "rekey", RoomID: o.room, DeviceID: m1.id, KeyEpoch: 2, RosterRev: 2}
	_ = msg.Seal(m1.keys.Wrap, rnd(12), []byte(`{"v":3}`))
	if r := o.ownerPost("devices/kick", map[string]any{"device_id": m2.id, "next_epoch": 2, "mailbox": []v3proto.MailboxMsg{msg}}); r.code != 200 {
		t.Fatalf("kick: %d %s", r.code, r.body)
	}
	e.clk.Advance(29 * 24 * time.Hour)
	o.get("devices", "") // keep the room active
	e.s.gc()
	if r := m1.get("mailbox", ""); r.code != 200 || !bytes.Contains(r.body, []byte(`"kind":"rekey"`)) {
		t.Fatalf("mailbox within retention: %d %s", r.code, r.body)
	}
	e2 := newEnv(t, nil) // same scenario, but the member never fetched
	o, _ = mustOwner(e2)
	m1, m2 = o.mustEnroll(t), o.mustEnroll(t)
	msg.RoomID, msg.DeviceID = o.room, m1.id
	if r := o.ownerPost("devices/kick", map[string]any{"device_id": m2.id, "next_epoch": 2, "mailbox": []v3proto.MailboxMsg{msg}}); r.code != 200 {
		t.Fatalf("kick: %d %s", r.code, r.body)
	}
	e2.clk.Advance(31 * 24 * time.Hour)
	o.get("devices", "")
	e2.s.gc()
	if r := m1.get("mailbox", ""); r.code != 410 || r.errCode() != "mailbox_expired" {
		t.Fatalf("expired mailbox: %d %s", r.code, r.body)
	}
}
