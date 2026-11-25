package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/ecdh"
	"crypto/rand"
	"encoding/json"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"polaclip-relay/internal/v3proto"
)

func TestMain(m *testing.M) {
	log.SetOutput(io.Discard)
	os.Exit(m.Run())
}

// ---------------------------------------------------------------- clock

type fakeClock struct {
	mu sync.Mutex
	t  time.Time
}

func (c *fakeClock) Now() time.Time { c.mu.Lock(); defer c.mu.Unlock(); return c.t }
func (c *fakeClock) Advance(d time.Duration) {
	c.mu.Lock()
	c.t = c.t.Add(d)
	c.mu.Unlock()
}

func rnd(n int) []byte {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return b
}

func rndHex() string { return v3proto.Hex(rnd(16)) }

// ---------------------------------------------------------------- env

type env struct {
	t     *testing.T
	clk   *fakeClock
	cfg   Config
	s     *server
	hs    *httptest.Server
	admin []byte
}

// testConfig is the no-flag default: private profile, -rooms=token.
func testConfig(t *testing.T) (Config, []byte) {
	t.Helper()
	admin := rnd(32)
	dir := t.TempDir()
	tokFile := filepath.Join(dir, "admin.token")
	if err := os.WriteFile(tokFile, []byte(v3proto.B64u(admin)+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	cfg, _, err := parseConfig([]string{"-admin-token-file", tokFile, "-state-file", filepath.Join(dir, "state.json")}, io.Discard)
	if err != nil {
		t.Fatal(err)
	}
	cfg.Guard.PairTimeout = 5 * time.Second
	return cfg, admin
}

func newEnv(t *testing.T, mutate func(*Config)) *env {
	t.Helper()
	cfg, admin := testConfig(t)
	if mutate != nil {
		mutate(&cfg)
	}
	if err := cfg.validate(); err != nil {
		t.Fatal(err)
	}
	e := &env{t: t, clk: &fakeClock{t: time.Unix(1764057600, 0)}, cfg: cfg, admin: admin}
	e.start()
	t.Cleanup(e.stop)
	return e
}

func (e *env) start() {
	s, err := newServer(e.cfg, e.clk.Now)
	if err != nil {
		e.t.Fatal(err)
	}
	e.s = s
	e.hs = httptest.NewServer(s.handler())
}

func (e *env) stop() {
	if e.hs != nil {
		e.s.closeAll()
		e.hs.CloseClientConnections()
		e.hs.Close()
		e.hs = nil
	}
}

// restart simulates a relay process restart on the same state file.
func (e *env) restart() { e.stop(); e.start() }

type resp struct {
	code int
	body []byte
	hdr  http.Header
}

func (r resp) json(t *testing.T, v any) {
	t.Helper()
	if err := json.Unmarshal(r.body, v); err != nil {
		t.Fatalf("decode %q: %v", r.body, err)
	}
}

func (r resp) errCode() string {
	var m map[string]any
	_ = json.Unmarshal(r.body, &m)
	s, _ := m["error"].(string)
	return s
}

// do sends a request. path is the signed (base-stripped) path.
func (e *env) do(method, path, query string, body []byte, creds *v3proto.ClientCreds, hdr map[string]string) resp {
	e.t.Helper()
	u := e.hs.URL + e.cfg.BasePath + path
	if query != "" {
		u += "?" + query
	}
	var rd io.Reader
	if body != nil {
		rd = bytes.NewReader(body)
	}
	req, err := http.NewRequest(method, u, rd)
	if err != nil {
		e.t.Fatal(err)
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	for k, v := range hdr {
		req.Header.Set(k, v)
	}
	if creds != nil {
		creds.SignRequest(req, path, body, e.clk.Now().Unix(), rnd(16))
	}
	res, err := e.hs.Client().Do(req)
	if err != nil {
		e.t.Fatal(err)
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(res.Body)
	return resp{res.StatusCode, b, res.Header}
}

// ---------------------------------------------------------------- devices / group

type group struct {
	room   string
	epoch  uint32
	secret []byte
	keys   v3proto.GroupKeys
}

func newGroup(t *testing.T, room string, secret []byte, epoch uint32) *group {
	k, err := v3proto.DeriveGroupKeys(room, secret, epoch)
	if err != nil {
		t.Fatal(err)
	}
	return &group{room, epoch, secret, k}
}

type dev struct {
	e        *env
	room     string
	id       string
	secret   []byte
	keys     v3proto.DeviceKeys
	ownerKey []byte // owner only
	instance string
	seq      uint64
}

func newDev(e *env, room string) *dev {
	d := &dev{e: e, room: room, id: rndHex(), secret: rnd(32), instance: v3proto.B64u(rnd(8))}
	k, err := v3proto.DeriveDeviceKeys(room, d.id, d.secret)
	if err != nil {
		e.t.Fatal(err)
	}
	d.keys = k
	return d
}

func (d *dev) creds() *v3proto.ClientCreds {
	return &v3proto.ClientCreds{DeviceID: d.id, DevKey: d.keys.RelayAuth}
}

func (d *dev) ownerCreds() *v3proto.ClientCreds {
	c := d.creds()
	c.OwnerKey = d.ownerKey
	return c
}

func (d *dev) api(p string) string { return "/r/" + d.room + "/api/" + p }

func (d *dev) get(p, q string) resp { return d.e.do("GET", d.api(p), q, nil, d.creds(), nil) }
func (d *dev) post(p string, v any) resp {
	return d.e.do("POST", d.api(p), "", mustJSON(v), d.creds(), nil)
}
func (d *dev) ownerPost(p string, v any) resp {
	return d.e.do("POST", d.api(p), "", mustJSON(v), d.ownerCreds(), nil)
}

func mustJSON(v any) []byte {
	if b, ok := v.([]byte); ok {
		return b
	}
	b, err := json.Marshal(v)
	if err != nil {
		panic(err)
	}
	return b
}

// newOwner creates a room via room/init (admin-signed when adminKey != nil).
func newOwner(e *env, adminKey []byte) (*dev, *group, resp) {
	room := rndHex()
	o := newDev(e, room)
	osec := rnd(32)
	ok, _ := v3proto.DeriveOwnerKeys(room, osec)
	o.ownerKey = ok.AuthRelay
	body := mustJSON(map[string]any{"owner_auth": v3proto.B64u(ok.AuthRelay),
		"device": map[string]string{"device_id": o.id, "relay_auth_key": v3proto.B64u(o.keys.RelayAuth)}, "epoch": 1})
	c := o.creds()
	c.AdminKey = adminKey
	r := e.do("POST", o.api("room/init"), "", body, c, nil)
	return o, newGroup(e.t, room, rnd(32), 1), r
}

func mustOwner(e *env) (*dev, *group) {
	e.t.Helper()
	o, g, r := newOwner(e, e.admin)
	if r.code != 201 {
		e.t.Fatalf("room/init: %d %s", r.code, r.body)
	}
	return o, g
}

// enroll registers a member directly (owner-signed §6.3).
func (o *dev) enroll(t *testing.T) (*dev, resp) {
	m := newDev(o.e, o.room)
	r := o.ownerPost("devices/enroll", map[string]string{"device_id": m.id, "relay_auth_key": v3proto.B64u(m.keys.RelayAuth),
		"created_at": "2026-11-25T08:00:00Z"})
	return m, r
}

func (o *dev) mustEnroll(t *testing.T) *dev {
	t.Helper()
	m, r := o.enroll(t)
	if r.code != 201 {
		t.Fatalf("enroll: %d %s", r.code, r.body)
	}
	return m
}

// envelope seals raw into a §4 envelope from d.
func (d *dev) envelope(t *testing.T, g *group, kind, mime string, raw []byte, eph bool, ttl int, target string) []byte {
	t.Helper()
	inner, _, err := v3proto.BuildInner(kind, mime, raw, 0)
	if err != nil {
		t.Fatal(err)
	}
	mk := "text"
	if kind == "image" {
		mk = "image"
	}
	d.seq++
	e := v3proto.Envelope{V: 3, Kind: "e2ee", Alg: "A256GCM", RoomID: d.room, KeyEpoch: g.epoch, SenderDeviceID: d.id,
		InstanceID: d.instance, Seq: d.seq, Ts: d.e.clk.Now().Unix(), MetaKind: mk, Ephemeral: eph, TTLSeconds: ttl, TargetDeviceID: target}
	if err := e.Seal(g.keys.Content, rnd(12), inner); err != nil {
		t.Fatal(err)
	}
	return e.Marshal()
}

// rawEnvelope builds an envelope whose ciphertext is ctLen random bytes
// (the relay never decrypts; used for size-quota tests).
func (d *dev) rawEnvelope(g *group, metaKind string, ctLen int) []byte {
	d.seq++
	e := v3proto.Envelope{V: 3, Kind: "e2ee", Alg: "A256GCM", RoomID: d.room, KeyEpoch: g.epoch, SenderDeviceID: d.id,
		InstanceID: d.instance, Seq: d.seq, Ts: d.e.clk.Now().Unix(), MetaKind: metaKind, Nonce: v3proto.B64u(rnd(12)),
		Ciphertext: v3proto.B64u(rnd(ctLen))}
	return e.Marshal()
}

func (d *dev) clip(env []byte) resp { return d.e.do("POST", d.api("clip"), "", env, d.creds(), nil) }

// open decrypts and parses an envelope received from the relay.
func openEnvelope(t *testing.T, g *group, data []byte) (v3proto.InnerHeader, []byte, v3proto.Envelope) {
	t.Helper()
	var e v3proto.Envelope // receivers ignore unknown fields (id, created_at), S11
	if err := json.Unmarshal(data, &e); err != nil {
		t.Fatal(err)
	}
	inner, err := e.Open(g.keys.Content)
	if err != nil {
		t.Fatalf("open envelope: %v", err)
	}
	h, raw, err := v3proto.ParseInner(inner, e.MetaKind, e.Ephemeral)
	if err != nil {
		t.Fatalf("parse inner: %v", err)
	}
	return h, raw, e
}

// ---------------------------------------------------------------- SSE

type sseEvent struct {
	name string
	data []byte
}

type sseConn struct {
	code   int
	events chan sseEvent
	closed chan struct{}
	cancel context.CancelFunc
}

func (d *dev) events(t *testing.T, query, lanHint string) *sseConn {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	u := d.e.hs.URL + d.e.cfg.BasePath + d.api("events")
	if query != "" {
		u += "?" + query
	}
	req, _ := http.NewRequestWithContext(ctx, "GET", u, nil)
	if lanHint != "" {
		req.Header.Set(v3proto.HdrLanHint, lanHint)
	}
	d.creds().SignRequest(req, d.api("events"), nil, d.e.clk.Now().Unix(), rnd(16))
	res, err := d.e.hs.Client().Do(req)
	if err != nil {
		cancel()
		t.Fatal(err)
	}
	sc := &sseConn{code: res.StatusCode, events: make(chan sseEvent, 256), closed: make(chan struct{}), cancel: cancel}
	t.Cleanup(cancel)
	if res.StatusCode != 200 {
		res.Body.Close()
		close(sc.closed)
		return sc
	}
	go func() {
		defer close(sc.closed)
		defer res.Body.Close()
		br := bufio.NewReader(res.Body)
		var ev sseEvent
		for {
			line, err := br.ReadString('\n')
			if err != nil {
				return
			}
			line = strings.TrimRight(line, "\n")
			switch {
			case strings.HasPrefix(line, "event: "):
				ev.name = line[7:]
			case strings.HasPrefix(line, "data: "):
				ev.data = []byte(line[6:])
			case line == "" && ev.name != "":
				sc.events <- ev
				ev = sseEvent{}
			}
		}
	}()
	return sc
}

// next returns the next event named name, skipping others.
func (sc *sseConn) next(t *testing.T, name string) sseEvent {
	t.Helper()
	timeout := time.After(5 * time.Second)
	for {
		select {
		case ev := <-sc.events:
			if ev.name == name {
				return ev
			}
		case <-sc.closed:
			// drain anything still buffered
			for {
				select {
				case ev := <-sc.events:
					if ev.name == name {
						return ev
					}
				default:
					t.Fatalf("stream closed before event %q", name)
				}
			}
		case <-timeout:
			t.Fatalf("timeout waiting for event %q", name)
		}
	}
}

func (sc *sseConn) waitClosed(t *testing.T) {
	t.Helper()
	select {
	case <-sc.closed:
	case <-time.After(5 * time.Second):
		t.Fatal("stream not closed")
	}
}

// ---------------------------------------------------------------- pairing joiner

type joiner struct {
	priv  *ecdh.PrivateKey
	nJ    []byte
	name  string
	plat  string
	token []byte // invite_token
	sid   string
	slot  string // b64u(slot_token)

	sessionID []byte
	th, dh    []byte
	kSeal     []byte
	kConfirm  []byte
	sas       string
}

func newJoiner(inviteToken []byte, sid string) *joiner {
	p, _ := ecdh.P256().GenerateKey(rand.Reader)
	return &joiner{priv: p, nJ: rnd(16), name: "Test Pixel", plat: "android", token: inviteToken, sid: sid,
		slot: v3proto.B64u(v3proto.SlotToken(inviteToken))}
}

func (j *joiner) commitBody() []byte {
	return mustJSON(map[string]any{"v": 3, "commit": v3proto.B64u(v3proto.PairCommit(j.priv.PublicKey().Bytes(), j.nJ)),
		"name": j.name, "platform": j.plat, "mode": "invite"})
}

// pairDo issues an unsigned pairing request carrying the slot token.
func (e *env) pairDo(method, room, sid, step, query string, body []byte, slot string) resp {
	hdr := map[string]string{}
	if slot != "" {
		hdr[v3proto.HdrSlotToken] = slot
	}
	return e.do(method, "/r/"+room+"/api/pair/"+sid+"/"+step, query, body, nil, hdr)
}
