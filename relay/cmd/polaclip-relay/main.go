// polaclip-relay is the public, multi-room, end-to-end-encrypted *blind* relay
// for PolaClip. It speaks PolaClip sync protocol v2.1 (the same wire format as
// the embedded macOS LocalSyncHub) once per room under /r/{room_id}/api/...
//
// The relay never inspects or decrypts `kind: "e2ee"` envelopes: it routes the
// opaque JSON, keeps it only in volatile memory, and never writes any clip
// content to disk or to logs. Zero third-party dependencies.
package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"os/signal"
	"regexp"
	"runtime/debug"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
	"unicode/utf8"
)

const (
	serviceName     = "polaclip-relay"
	protocolVersion = "v2.1"

	// healthJSON is the exact body of the unauthenticated GET /api/health.
	healthJSON = `{"ok":true,"service":"polaclip-relay","protocol":"v2.1","features":["rooms","e2ee","lan_signal","target_device_id","ephemeral","kick"]}`

	minTokenLen = 16
	maxTokenLen = 512

	defaultListen = "127.0.0.1:8768"
)

// limits are the relay guardrails. Tests shrink them; production uses defaults.
type limits struct {
	MaxRooms       int           // active rooms
	MaxSubsPerRoom int           // concurrent SSE subscribers per room
	MaxBody        int64         // largest POST body (Content-Length)
	MaxHistItems   int           // history items per room
	MaxRoomBytes   int64         // history bytes per room
	MaxGlobalBytes int64         // history bytes across all rooms
	MaxInflight    int64         // POST body bytes being received at once
	IdleTTL        time.Duration // idle room GC threshold
	CatchUpWindow  time.Duration // `since` replay only for items newer than this
	SubQueueFrames int           // queued SSE frames per subscriber
	SubQueueBytes  int64         // queued SSE bytes per subscriber
}

func defaultLimits() limits {
	return limits{
		MaxRooms:       2000,
		MaxSubsPerRoom: 24,
		MaxBody:        16 << 20,
		MaxHistItems:   24,
		MaxRoomBytes:   16 << 20,
		MaxGlobalBytes: 512 << 20,
		MaxInflight:    64 << 20,
		IdleTTL:        24 * time.Hour,
		CatchUpWindow:  10 * time.Minute,
		SubQueueFrames: 32,
		SubQueueBytes:  48 << 20,
	}
}

var roomIDRe = regexp.MustCompile(`^[A-Za-z0-9_-]{16,64}$`)

// ---------------------------------------------------------------- data model

// clip is one relayed item. It is immutable once created.
type clip struct {
	id             int64
	kind           string // text | image | otp | e2ee
	mime           string
	size           int
	hash           string
	device         string
	deviceID       string
	platform       string
	created        time.Time
	targetDevice   string
	targetDeviceID string
	ttl            float64 // seconds; 0 = none
	ephemeral      bool

	raw   []byte                     // text / otp / image bytes (nil for e2ee)
	extra map[string]json.RawMessage // e2ee: opaque pass-through fields, minus ciphertext
	ct    json.RawMessage            // e2ee: the ciphertext JSON string, untouched
}

func (c *clip) targeted() bool { return c.targetDeviceID != "" || c.targetDevice != "" }

func (c *clip) cost() int64 {
	n := int64(len(c.raw)) + int64(len(c.ct)) + 512
	for k, v := range c.extra {
		n += int64(len(k) + len(v))
	}
	return n
}

// reservedKeys are written by the relay itself; they are never passed through
// from an e2ee envelope. `text` and `data_base64` are dropped as well so a
// buggy client can never leak plaintext through an e2ee envelope.
var reservedKeys = map[string]bool{
	"id": true, "kind": true, "mime": true, "size_bytes": true, "hash": true,
	"device": true, "device_id": true, "platform": true, "created_at": true,
	"target_device": true, "target_device_id": true, "ttl_seconds": true,
	"ephemeral": true, "ciphertext": true, "text": true, "data_base64": true,
}

func jsonStr(s string) json.RawMessage {
	b, _ := json.Marshal(s)
	return b
}

func jsonVal(v any) json.RawMessage {
	b, _ := json.Marshal(v)
	return b
}

// wire renders the clip as protocol JSON. full=false is the "meta" form:
// images omit data_base64 and e2ee envelopes omit ciphertext (both are then
// fetched through /api/history/{id}/raw).
func (c *clip) wire(full bool) []byte {
	m := make(map[string]json.RawMessage, len(c.extra)+16)
	for k, v := range c.extra {
		m[k] = v
	}
	m["id"] = jsonVal(c.id)
	m["kind"] = jsonStr(c.kind)
	m["mime"] = jsonStr(c.mime)
	m["size_bytes"] = jsonVal(c.size)
	m["hash"] = jsonStr(c.hash)
	m["device"] = jsonStr(c.device)
	if c.deviceID != "" {
		m["device_id"] = jsonStr(c.deviceID)
	}
	m["platform"] = jsonStr(c.platform)
	m["created_at"] = jsonStr(c.created.UTC().Format(time.RFC3339))
	if c.targetDevice != "" {
		m["target_device"] = jsonStr(c.targetDevice)
	}
	if c.targetDeviceID != "" {
		m["target_device_id"] = jsonStr(c.targetDeviceID)
	}
	if c.ttl > 0 {
		m["ttl_seconds"] = jsonVal(c.ttl)
	}
	if c.ephemeral {
		m["ephemeral"] = json.RawMessage("true")
	}
	switch c.kind {
	case "image":
		if full {
			enc := base64.StdEncoding.EncodeToString(c.raw)
			m["data_base64"] = json.RawMessage(`"` + enc + `"`) // base64 needs no escaping
		}
	case "e2ee":
		if full {
			m["ciphertext"] = c.ct
		}
	default:
		m["text"] = jsonStr(strings.ToValidUTF8(string(c.raw), "�"))
	}
	b, _ := json.Marshal(m)
	return b
}

func sseFrame(event string, data []byte) []byte {
	out := make([]byte, 0, len(data)+len(event)+16)
	out = append(out, "event: "...)
	out = append(out, event...)
	out = append(out, "\ndata: "...)
	out = append(out, data...)
	out = append(out, "\n\n"...)
	return out
}

// rawBody returns what /history/{id}/raw and /clip?raw=1 serve.
func (c *clip) rawBody() (contentType string, body []byte) {
	switch c.kind {
	case "e2ee":
		return "application/json", c.wire(true)
	case "image":
		return c.mime, c.raw
	default:
		return "text/plain; charset=utf-8", c.raw
	}
}

type deviceInfo struct {
	ID          string `json:"id,omitempty"`
	Name        string `json:"name"`
	Platform    string `json:"platform"`
	ConnectedAt string `json:"connected_at"`
	LanURL      string `json:"lan_url,omitempty"`
}

// sub is one SSE subscriber.
type sub struct {
	deviceID    string
	name        string
	platform    string
	lanURL      string
	connectedAt time.Time
	metaOnly    bool

	ch      chan []byte
	pending atomic.Int64
	done    chan struct{}
	once    sync.Once
	final   []byte // written before `done` is closed
}

func newSub(queueFrames int) *sub {
	return &sub{ch: make(chan []byte, queueFrames), done: make(chan struct{})}
}

func (b *sub) terminate(final []byte) {
	b.once.Do(func() {
		b.final = final
		close(b.done)
	})
}

func (b *sub) accepts(c *clip) bool {
	if c.targetDeviceID != "" {
		return b.deviceID == c.targetDeviceID
	}
	if c.targetDevice != "" {
		return b.name == c.targetDevice
	}
	return true
}

func (b *sub) info() deviceInfo {
	return deviceInfo{ID: b.deviceID, Name: b.name, Platform: b.platform,
		ConnectedAt: b.connectedAt.UTC().Format(time.RFC3339), LanURL: b.lanURL}
}

type room struct {
	id         string
	hash       [32]byte // SHA-256(room_auth)
	lastActive time.Time
	nextID     int64
	hist       []*clip // newest first
	histBytes  int64
	subs       []*sub // connection order
}

type server struct {
	lim       limits
	now       func() time.Time
	pingEvery time.Duration

	mu        sync.Mutex
	rooms     map[string]*room
	histBytes int64

	inflight atomic.Int64

	// instanceID is random per process start; it rides in every SSE `ready`
	// so clients can tell a restarted relay (ids begin again) from a reconnect.
	instanceID string
}

func newInstanceID() string {
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		return fmt.Sprintf("t%x", time.Now().UnixNano())
	}
	return hex.EncodeToString(b)
}

func newServer(lim limits) *server {
	return &server{lim: lim, now: time.Now, pingEvery: 20 * time.Second, rooms: map[string]*room{}, instanceID: newInstanceID()}
}

// ---------------------------------------------------------------- helpers

// clean strips control characters and truncates to max runes.
func clean(s string, max int) string {
	s = strings.TrimSpace(s)
	var b strings.Builder
	n := 0
	for _, r := range s {
		if r == utf8.RuneError || r < 0x20 || r == 0x7f {
			continue
		}
		if n >= max {
			break
		}
		b.WriteRune(r)
		n++
	}
	return b.String()
}

// sanitizeLanURL keeps only scheme://host:port of a private/LAN/tailnet
// address. Anything else is dropped so the relay can never be used to point
// peers at public hosts or smuggle credentials/paths.
func sanitizeLanURL(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" || len(raw) > 200 {
		return ""
	}
	u, err := url.Parse(raw)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.User != nil || u.Host == "" {
		return ""
	}
	host := u.Hostname()
	if port := u.Port(); port != "" {
		n, err := strconv.Atoi(port)
		if err != nil || n < 1 || n > 65535 {
			return ""
		}
	}
	if !lanHostOK(host) {
		return ""
	}
	return u.Scheme + "://" + u.Host
}

var cgnat = netip.MustParsePrefix("100.64.0.0/10")

func lanHostOK(host string) bool {
	lh := strings.ToLower(host)
	if strings.HasSuffix(lh, ".local") || strings.HasSuffix(lh, ".ts.net") {
		return len(lh) > 6
	}
	ip, err := netip.ParseAddr(strings.Trim(host, "[]"))
	if err != nil {
		return false
	}
	ip = ip.Unmap()
	return ip.IsPrivate() || ip.IsLinkLocalUnicast() || cgnat.Contains(ip)
}

func writeJSON(w http.ResponseWriter, status int, body string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_, _ = io.WriteString(w, body)
}

func writeText(w http.ResponseWriter, status int, body string) {
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.WriteHeader(status)
	_, _ = io.WriteString(w, body)
}

// tokenFrom mirrors the Clipline/PolaClip hub: Authorization: Bearer, else
// X-Token, else ?token=.
func tokenFrom(r *http.Request) string {
	if a := r.Header.Get("Authorization"); len(a) > 7 && strings.EqualFold(a[:7], "bearer ") {
		return strings.TrimSpace(a[7:])
	}
	if x := r.Header.Get("X-Token"); x != "" {
		return strings.TrimSpace(x)
	}
	return strings.TrimSpace(r.URL.Query().Get("token"))
}

// ---------------------------------------------------------------- routing

type routeKind int

const (
	rtHealth routeKind = iota + 1
	rtDevices
	rtKick
	rtClipGet
	rtClipPost
	rtHistory
	rtHistoryRaw
	rtEvents
)

// resolve maps method+path to a route without touching any room state.
func resolve(method, rest string) (rk routeKind, id int64, status int, allow string) {
	rest = strings.Trim(rest, "/")
	switch {
	case rest == "health":
		allow = "GET"
		if method == http.MethodGet {
			return rtHealth, 0, 0, ""
		}
	case rest == "devices":
		allow = "GET"
		if method == http.MethodGet {
			return rtDevices, 0, 0, ""
		}
	case rest == "devices/kick":
		allow = "POST"
		if method == http.MethodPost {
			return rtKick, 0, 0, ""
		}
	case rest == "clip":
		allow = "GET, POST"
		switch method {
		case http.MethodGet:
			return rtClipGet, 0, 0, ""
		case http.MethodPost:
			return rtClipPost, 0, 0, ""
		}
	case rest == "history":
		allow = "GET"
		if method == http.MethodGet {
			return rtHistory, 0, 0, ""
		}
	case rest == "events":
		allow = "GET"
		if method == http.MethodGet {
			return rtEvents, 0, 0, ""
		}
	case strings.HasPrefix(rest, "history/") && strings.HasSuffix(rest, "/raw"):
		allow = "GET"
		idStr := strings.TrimSuffix(strings.TrimPrefix(rest, "history/"), "/raw")
		n, err := strconv.ParseInt(idStr, 10, 64)
		if err != nil || n <= 0 {
			return 0, 0, http.StatusNotFound, ""
		}
		if method == http.MethodGet {
			return rtHistoryRaw, n, 0, ""
		}
	default:
		return 0, 0, http.StatusNotFound, ""
	}
	return 0, 0, http.StatusMethodNotAllowed, allow
}

func (s *server) handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/health", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, healthJSON)
	})
	mux.HandleFunc("/r/{room}/api/{rest...}", s.roomHandler)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("Cache-Control", "no-store")
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("Referrer-Policy", "no-referrer")
		mux.ServeHTTP(w, r)
	})
}

func (s *server) roomHandler(w http.ResponseWriter, r *http.Request) {
	rk, histID, status, allow := resolve(r.Method, r.PathValue("rest"))
	if status != 0 {
		if allow != "" {
			w.Header().Set("Allow", allow)
		}
		writeText(w, status, http.StatusText(status))
		return
	}
	roomID := r.PathValue("room")
	if !roomIDRe.MatchString(roomID) {
		writeText(w, http.StatusBadRequest, "invalid room id")
		return
	}
	// Authorization happens before ANY body byte is read.
	rm, code := s.authRoom(roomID, tokenFrom(r))
	switch code {
	case http.StatusOK:
	case http.StatusServiceUnavailable:
		w.Header().Set("Retry-After", "60")
		writeText(w, code, "relay at room capacity")
		return
	default:
		writeText(w, http.StatusUnauthorized, "unauthorized")
		return
	}

	switch rk {
	case rtHealth:
		writeJSON(w, http.StatusOK, `{"ok":true}`)
	case rtDevices:
		s.handleDevices(w, rm)
	case rtKick:
		s.handleKick(w, r, rm)
	case rtClipGet:
		s.handleClipGet(w, r, rm)
	case rtClipPost:
		s.handleClipPost(w, r, rm)
	case rtHistory:
		s.handleHistory(w, rm)
	case rtHistoryRaw:
		s.handleHistoryRaw(w, rm, histID)
	case rtEvents:
		s.handleEvents(w, r, rm)
	}
}

// authRoom verifies the room token (constant time) or auto-provisions the
// room on first use with a strong token. 200 ok, 401 bad/unknown, 503 full.
func (s *server) authRoom(id, token string) (*room, int) {
	if token == "" || len(token) > maxTokenLen {
		return nil, http.StatusUnauthorized
	}
	h := sha256.Sum256([]byte(token))
	s.mu.Lock()
	defer s.mu.Unlock()
	now := s.now()
	if rm, ok := s.rooms[id]; ok {
		if subtle.ConstantTimeCompare(h[:], rm.hash[:]) != 1 {
			return nil, http.StatusUnauthorized
		}
		rm.lastActive = now
		return rm, http.StatusOK
	}
	if len(token) < minTokenLen {
		return nil, http.StatusUnauthorized
	}
	if len(s.rooms) >= s.lim.MaxRooms {
		return nil, http.StatusServiceUnavailable
	}
	rm := &room{id: id, hash: h, lastActive: now}
	s.rooms[id] = rm
	return rm, http.StatusOK
}

// ---------------------------------------------------------------- devices

func devicesLocked(rm *room) []deviceInfo {
	byKey := map[string]deviceInfo{}
	for _, b := range rm.subs { // later connections win
		key := b.deviceID
		if key == "" {
			key = b.name
		}
		byKey[key] = b.info()
	}
	out := make([]deviceInfo, 0, len(byKey))
	for _, d := range byKey {
		out = append(out, d)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Name != out[j].Name {
			return out[i].Name < out[j].Name
		}
		return out[i].ID < out[j].ID
	})
	return out
}

func (s *server) handleDevices(w http.ResponseWriter, rm *room) {
	s.mu.Lock()
	devs := devicesLocked(rm)
	s.mu.Unlock()
	b, _ := json.Marshal(devs)
	writeJSON(w, http.StatusOK, string(b))
}

// enqueue pushes a frame to a subscriber without blocking. A subscriber whose
// queue overflows is dropped (it can reconnect with ?since=).
func (s *server) enqueue(b *sub, frame []byte) {
	n := int64(len(frame))
	if b.pending.Add(n) > s.lim.SubQueueBytes && len(b.ch) > 0 {
		b.pending.Add(-n)
		b.terminate(nil)
		return
	}
	select {
	case b.ch <- frame:
	default:
		b.pending.Add(-n)
		b.terminate(nil)
	}
}

func (s *server) broadcastDevices(rm *room) {
	s.mu.Lock()
	devs := devicesLocked(rm)
	subs := append([]*sub(nil), rm.subs...)
	s.mu.Unlock()
	if len(subs) == 0 {
		return
	}
	b, _ := json.Marshal(devs)
	frame := sseFrame("devices", b)
	for _, sb := range subs {
		s.enqueue(sb, frame)
	}
}

func (s *server) removeSub(rm *room, sb *sub) {
	s.mu.Lock()
	found := false
	for i, x := range rm.subs {
		if x == sb {
			rm.subs = append(rm.subs[:i:i], rm.subs[i+1:]...)
			found = true
			break
		}
	}
	rm.lastActive = s.now()
	s.mu.Unlock()
	if found {
		s.broadcastDevices(rm)
	}
}

// ---------------------------------------------------------------- body guard

// readBody enforces 0 <= Content-Length <= max BEFORE reading a byte, then
// reads exactly Content-Length bytes. It writes the error response itself.
func (s *server) readBody(w http.ResponseWriter, r *http.Request, max int64) ([]byte, bool) {
	cl := r.ContentLength
	if cl < 0 {
		writeText(w, http.StatusBadRequest, "bad content-length")
		return nil, false
	}
	if cl > max {
		w.Header().Set("Connection", "close")
		writeText(w, http.StatusRequestEntityTooLarge, "too large")
		return nil, false
	}
	if cl == 0 || r.Body == nil {
		return nil, true
	}
	if s.inflight.Add(cl) > s.lim.MaxInflight {
		s.inflight.Add(-cl)
		w.Header().Set("Retry-After", "5")
		writeText(w, http.StatusServiceUnavailable, "busy")
		return nil, false
	}
	defer s.inflight.Add(-cl)
	_ = http.NewResponseController(w).SetReadDeadline(time.Now().Add(2 * time.Minute))
	buf := make([]byte, cl)
	if _, err := io.ReadFull(io.LimitReader(r.Body, cl), buf); err != nil {
		writeText(w, http.StatusBadRequest, "short body")
		return nil, false
	}
	return buf, true
}

// ---------------------------------------------------------------- POST /clip

type clipErr struct {
	status int
	msg    string
}

func (e *clipErr) Error() string { return e.msg }

func strField(obj map[string]json.RawMessage, k string) (string, bool) {
	v, ok := obj[k]
	if !ok {
		return "", false
	}
	var s string
	if json.Unmarshal(v, &s) != nil {
		return "", false
	}
	return s, true
}

func hashOf(kind string, parts ...[]byte) string {
	h := sha256.New()
	h.Write([]byte(kind))
	h.Write([]byte{0})
	for _, p := range parts {
		h.Write(p)
	}
	return hex.EncodeToString(h.Sum(nil))
}

func decodeB64(s string) ([]byte, error) {
	if b, err := base64.StdEncoding.DecodeString(s); err == nil {
		return b, nil
	}
	return base64.RawStdEncoding.DecodeString(strings.TrimRight(s, "="))
}

func imageMime(m string) string {
	m = strings.ToLower(strings.TrimSpace(strings.SplitN(m, ";", 2)[0]))
	if len(m) > 6 && len(m) <= 40 && strings.HasPrefix(m, "image/") {
		for _, c := range m[6:] {
			if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '.' || c == '+' || c == '-') {
				return "image/png"
			}
		}
		return m
	}
	return "image/png"
}

// parseClip turns a POST body into a clip. It never decrypts e2ee envelopes:
// only the routing metadata the sender put in the clear is read.
func parseClip(r *http.Request, body []byte) (*clip, *clipErr) {
	h := r.Header
	ct := strings.ToLower(h.Get("Content-Type"))
	c := &clip{
		kind:           "text",
		mime:           "text/plain; charset=utf-8",
		device:         clean(h.Get("X-Device"), 128),
		deviceID:       clean(h.Get("X-Device-Id"), 128),
		platform:       clean(h.Get("X-Platform"), 32),
		targetDeviceID: clean(h.Get("X-Target-Device-Id"), 128),
		targetDevice:   clean(h.Get("X-Target-Device"), 128),
	}
	var ttl float64
	var ephemeral bool
	raw := body

	var obj map[string]json.RawMessage
	if strings.HasPrefix(ct, "application/json") {
		if json.Unmarshal(body, &obj) != nil {
			obj = nil // not a JSON object: treated as plain text, like the LAN hub
		}
	}
	if obj != nil {
		if v, ok := strField(obj, "device"); ok && clean(v, 128) != "" {
			c.device = clean(v, 128)
		}
		if v, ok := strField(obj, "device_id"); ok && clean(v, 128) != "" {
			c.deviceID = clean(v, 128)
		}
		if v, ok := strField(obj, "platform"); ok && clean(v, 32) != "" {
			c.platform = clean(v, 32)
		}
		if v, ok := strField(obj, "target_device_id"); ok && clean(v, 128) != "" {
			c.targetDeviceID = clean(v, 128)
		}
		if v, ok := strField(obj, "target_device"); ok && clean(v, 128) != "" {
			c.targetDevice = clean(v, 128)
		}
		if v, ok := obj["ttl_seconds"]; ok {
			_ = json.Unmarshal(v, &ttl)
		}
		if v, ok := obj["ephemeral"]; ok {
			_ = json.Unmarshal(v, &ephemeral)
		}
		kind, hasKind := strField(obj, "kind")
		if !hasKind {
			if _, ok := obj["data_base64"]; ok {
				kind = "image"
			} else {
				kind = "text"
			}
		}
		switch kind {
		case "e2ee":
			ctJSON, ok := obj["ciphertext"]
			var ctStr string
			if !ok || json.Unmarshal(ctJSON, &ctStr) != nil || ctStr == "" {
				return nil, &clipErr{http.StatusBadRequest, "e2ee envelope needs ciphertext"}
			}
			c.kind = "e2ee"
			c.mime = "application/json"
			c.ct = ctJSON
			c.size = len(ctStr)
			c.extra = make(map[string]json.RawMessage, len(obj))
			for k, v := range obj {
				if !reservedKeys[k] {
					c.extra[k] = v
				}
			}
			if mk, ok := strField(obj, "meta_kind"); ok && mk == "otp" {
				ephemeral = true // one-time codes are never kept, even inside an envelope
			}
			c.hash = hashOf("e2ee", ctJSON)
			raw = nil
		case "image":
			b64, ok := strField(obj, "data_base64")
			if !ok {
				return nil, &clipErr{http.StatusBadRequest, "empty"}
			}
			dec, err := decodeB64(b64)
			if err != nil || len(dec) == 0 {
				return nil, &clipErr{http.StatusBadRequest, "invalid data_base64"}
			}
			c.kind = "image"
			raw = dec
			mime, _ := strField(obj, "mime")
			c.mime = imageMime(mime)
		default:
			if kind == "otp" {
				c.kind = "otp"
			}
			t, _ := strField(obj, "text")
			raw = []byte(t)
		}
	} else if strings.HasPrefix(ct, "image/") {
		c.kind = "image"
		c.mime = imageMime(ct)
	}

	if c.kind != "e2ee" {
		if len(raw) == 0 {
			return nil, &clipErr{http.StatusBadRequest, "empty"}
		}
		c.raw = raw
		c.size = len(raw)
		c.hash = hashOf(c.kind, raw)
	}
	if c.device == "" {
		c.device = "unknown"
	}
	if c.platform == "" {
		c.platform = "other"
	}
	if c.kind == "otp" || ephemeral || ttl > 0 {
		c.ephemeral = true
		if ttl <= 0 {
			ttl = 60
		}
		if ttl > 3600 {
			ttl = 3600
		}
		c.ttl = ttl
	}
	return c, nil
}

func (s *server) handleClipPost(w http.ResponseWriter, r *http.Request, rm *room) {
	body, ok := s.readBody(w, r, s.lim.MaxBody)
	if !ok {
		return
	}
	c, perr := parseClip(r, body)
	if perr != nil {
		writeText(w, perr.status, perr.msg)
		return
	}
	body = nil

	s.mu.Lock()
	now := s.now()
	rm.lastActive = now
	if !c.ephemeral && len(rm.hist) > 0 {
		if latest := rm.hist[0]; latest.hash == c.hash && !latest.targeted() && !c.targeted() {
			s.mu.Unlock()
			writeJSON(w, http.StatusOK, `{"duplicate":true}`)
			return
		}
	}
	rm.nextID++
	c.id = rm.nextID
	c.created = now.UTC()
	if !c.ephemeral { // ephemeral / OTP clips are relayed live and never stored
		if !s.storeLocked(rm, c) {
			s.mu.Unlock()
			w.Header().Set("Retry-After", "30")
			writeText(w, http.StatusServiceUnavailable, "relay storage full")
			return
		}
	}
	var targets []*sub
	for _, sb := range rm.subs {
		if sb.accepts(c) {
			targets = append(targets, sb)
		}
	}
	s.mu.Unlock()

	var metaFrame, fullFrame []byte
	for _, sb := range targets {
		var f []byte
		if sb.metaOnly || (c.kind != "image" && c.kind != "e2ee") {
			if metaFrame == nil {
				metaFrame = sseFrame("clip", c.wire(false))
			}
			f = metaFrame
		} else {
			if fullFrame == nil {
				fullFrame = sseFrame("clip", c.wire(true))
			}
			f = fullFrame
		}
		s.enqueue(sb, f)
	}
	writeJSON(w, http.StatusOK, fmt.Sprintf(`{"duplicate":false,"id":%d,"delivered":%d}`, c.id, len(targets)))
}

// storeLocked inserts c at the head of the room history, evicting old items
// to honour the per-room and global caps. False means it cannot fit at all.
func (s *server) storeLocked(rm *room, c *clip) bool {
	need := c.cost()
	if need > s.lim.MaxGlobalBytes {
		return false
	}
	for len(rm.hist) > 0 && s.histBytes+need > s.lim.MaxGlobalBytes {
		s.popOldestLocked(rm)
	}
	if s.histBytes+need > s.lim.MaxGlobalBytes {
		others := make([]*room, 0, len(s.rooms))
		for _, o := range s.rooms {
			if o != rm && len(o.hist) > 0 {
				others = append(others, o)
			}
		}
		sort.Slice(others, func(i, j int) bool { return others[i].lastActive.Before(others[j].lastActive) })
		for _, o := range others {
			for len(o.hist) > 0 && s.histBytes+need > s.lim.MaxGlobalBytes {
				s.popOldestLocked(o)
			}
			if s.histBytes+need <= s.lim.MaxGlobalBytes {
				break
			}
		}
	}
	if s.histBytes+need > s.lim.MaxGlobalBytes {
		return false
	}
	rm.hist = append([]*clip{c}, rm.hist...)
	rm.histBytes += need
	s.histBytes += need
	for len(rm.hist) > s.lim.MaxHistItems || (len(rm.hist) > 1 && rm.histBytes > s.lim.MaxRoomBytes) {
		s.popOldestLocked(rm)
	}
	return true
}

func (s *server) popOldestLocked(rm *room) {
	n := len(rm.hist) - 1
	old := rm.hist[n]
	rm.hist[n] = nil
	rm.hist = rm.hist[:n]
	rm.histBytes -= old.cost()
	s.histBytes -= old.cost()
}

// ---------------------------------------------------------------- reads

func sharedLocked(rm *room) []*clip {
	out := make([]*clip, 0, len(rm.hist))
	for _, c := range rm.hist {
		if !c.targeted() {
			out = append(out, c)
		}
	}
	return out
}

func (s *server) handleHistory(w http.ResponseWriter, rm *room) {
	s.mu.Lock()
	items := sharedLocked(rm)
	s.mu.Unlock()
	var buf strings.Builder
	buf.WriteByte('[')
	for i, c := range items {
		if i > 0 {
			buf.WriteByte(',')
		}
		buf.Write(c.wire(false))
	}
	buf.WriteByte(']')
	writeJSON(w, http.StatusOK, buf.String())
}

func (s *server) handleClipGet(w http.ResponseWriter, r *http.Request, rm *room) {
	s.mu.Lock()
	items := sharedLocked(rm)
	s.mu.Unlock()
	if len(items) == 0 {
		w.WriteHeader(http.StatusNoContent)
		return
	}
	c := items[0]
	if r.URL.Query().Get("raw") == "1" {
		ct, body := c.rawBody()
		writeRaw(w, c, ct, body)
		return
	}
	writeJSON(w, http.StatusOK, string(c.wire(true)))
}

func (s *server) handleHistoryRaw(w http.ResponseWriter, rm *room, id int64) {
	s.mu.Lock()
	var found *clip
	for _, c := range rm.hist {
		if c.id == id {
			found = c
			break
		}
	}
	s.mu.Unlock()
	if found == nil {
		writeText(w, http.StatusNotFound, "not found")
		return
	}
	ct, body := found.rawBody()
	writeRaw(w, found, ct, body)
}

func writeRaw(w http.ResponseWriter, c *clip, contentType string, body []byte) {
	h := w.Header()
	h.Set("Content-Type", contentType)
	h.Set("Content-Length", strconv.Itoa(len(body)))
	h.Set("X-Clip-Kind", c.kind)
	h.Set("X-Clip-Hash", c.hash)
	h.Set("Content-Security-Policy", "default-src 'none'; sandbox")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(body)
}

// ---------------------------------------------------------------- kick

func (s *server) handleKick(w http.ResponseWriter, r *http.Request, rm *room) {
	body, ok := s.readBody(w, r, 8<<10)
	if !ok {
		return
	}
	var req struct {
		DeviceID string `json:"device_id"`
		Device   string `json:"device"`
	}
	_ = json.Unmarshal(body, &req)
	id, nm := strings.TrimSpace(req.DeviceID), strings.TrimSpace(req.Device)
	if id == "" && nm == "" {
		writeJSON(w, http.StatusBadRequest, `{"error":"device_id or device required"}`)
		return
	}
	n := s.kick(rm, id, nm)
	writeJSON(w, http.StatusOK, fmt.Sprintf(`{"kicked":%d}`, n))
}

func (s *server) kick(rm *room, id, name string) int {
	s.mu.Lock()
	rm.lastActive = s.now()
	var matched, keep []*sub
	for _, sb := range rm.subs {
		var hit bool
		if id != "" {
			hit = sb.deviceID == id || (sb.deviceID == "" && sb.name == id)
		} else {
			hit = sb.name == name || sb.deviceID == name
		}
		if hit {
			matched = append(matched, sb)
		} else {
			keep = append(keep, sb)
		}
	}
	rm.subs = keep
	s.mu.Unlock()
	for _, sb := range matched {
		payload := map[string]string{"reason": "kicked_by_host"}
		if sb.deviceID != "" {
			payload["device_id"] = sb.deviceID
		}
		b, _ := json.Marshal(payload)
		sb.terminate(sseFrame("revoked", b))
	}
	if len(matched) > 0 {
		s.broadcastDevices(rm)
	}
	return len(matched)
}

// ---------------------------------------------------------------- SSE

func (s *server) handleEvents(w http.ResponseWriter, r *http.Request, rm *room) {
	q := r.URL.Query()
	h := r.Header
	pick := func(qk, hk string) string {
		if v := q.Get(qk); v != "" {
			return v
		}
		return h.Get(hk)
	}
	sb := newSub(s.lim.SubQueueFrames)
	sb.name = clean(pick("device", "X-Device"), 128)
	if sb.name == "" {
		sb.name = "client"
	}
	sb.deviceID = clean(pick("device_id", "X-Device-Id"), 128)
	sb.platform = clean(pick("platform", "X-Platform"), 32)
	if sb.platform == "" {
		sb.platform = "other"
	}
	sb.lanURL = sanitizeLanURL(pick("lan_url", "X-Lan-Url"))
	sb.metaOnly = q.Get("meta") == "1"
	since, _ := strconv.ParseInt(q.Get("since"), 10, 64)

	s.mu.Lock()
	now := s.now()
	rm.lastActive = now
	if len(rm.subs) >= s.lim.MaxSubsPerRoom {
		// A reconnecting device may be shadowed by its own stale connection.
		evicted := false
		if sb.deviceID != "" {
			for i, old := range rm.subs {
				if old.deviceID == sb.deviceID {
					rm.subs = append(rm.subs[:i:i], rm.subs[i+1:]...)
					old.terminate(nil)
					evicted = true
					break
				}
			}
		}
		if !evicted {
			s.mu.Unlock()
			w.Header().Set("Retry-After", "30")
			writeText(w, http.StatusTooManyRequests, "too many subscribers")
			return
		}
	}
	sb.connectedAt = now
	rm.subs = append(rm.subs, sb)
	devs := devicesLocked(rm)
	latestID := rm.nextID
	var catchUp *clip
	if since > 0 {
		for _, c := range rm.hist { // newest first
			if sb.accepts(c) {
				if c.id > since && now.Sub(c.created) <= s.lim.CatchUpWindow {
					catchUp = c
				}
				break
			}
		}
	}
	s.mu.Unlock()
	defer s.removeSub(rm, sb)

	devsJSON, _ := json.Marshal(devs)
	ready := fmt.Sprintf(`{"clients":%d,"devices":%s,"latest_id":%d,"instance_id":%q}`, len(devs), devsJSON, latestID, s.instanceID)
	head := sseFrame("ready", []byte(ready))
	if catchUp != nil {
		self := false
		if sb.deviceID != "" && catchUp.deviceID != "" {
			self = sb.deviceID == catchUp.deviceID
		} else {
			self = catchUp.device == sb.name
		}
		if !self {
			head = append(head, sseFrame("clip", catchUp.wire(!sb.metaOnly))...)
		}
	}

	hd := w.Header()
	hd.Set("Content-Type", "text/event-stream")
	hd.Set("Cache-Control", "no-cache")
	hd.Set("Connection", "keep-alive")
	hd.Set("X-Accel-Buffering", "no")
	rc := http.NewResponseController(w)
	write := func(b []byte) error {
		_ = rc.SetWriteDeadline(time.Now().Add(15 * time.Second))
		if _, err := w.Write(b); err != nil {
			return err
		}
		return rc.Flush()
	}
	_ = rc.SetReadDeadline(time.Time{})
	w.WriteHeader(http.StatusOK)
	if write(head) != nil {
		return
	}
	s.broadcastDevices(rm)

	ping := time.NewTicker(s.pingEvery)
	defer ping.Stop()
	for {
		select {
		case f := <-sb.ch:
			sb.pending.Add(-int64(len(f)))
			if write(f) != nil {
				return
			}
		case <-ping.C:
			if write([]byte(": ping\n\n")) != nil {
				return
			}
		case <-sb.done:
			if sb.final != nil {
				_ = write(sb.final)
			}
			return
		case <-r.Context().Done():
			return
		}
	}
}

// ---------------------------------------------------------------- GC / lifecycle

// gc drops rooms that have no subscribers and were idle for IdleTTL.
func (s *server) gc(now time.Time) int {
	s.mu.Lock()
	defer s.mu.Unlock()
	n := 0
	for id, rm := range s.rooms {
		if len(rm.subs) == 0 && now.Sub(rm.lastActive) >= s.lim.IdleTTL {
			s.histBytes -= rm.histBytes
			delete(s.rooms, id)
			n++
		}
	}
	return n
}

func (s *server) janitor(ctx context.Context, every time.Duration) {
	t := time.NewTicker(every)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			if n := s.gc(s.now()); n > 0 {
				log.Printf("gc: removed %d idle room(s)", n)
			}
		}
	}
}

func (s *server) closeAll() {
	s.mu.Lock()
	var all []*sub
	for _, rm := range s.rooms {
		all = append(all, rm.subs...)
	}
	s.mu.Unlock()
	for _, sb := range all {
		sb.terminate(nil)
	}
}

func (s *server) stats() (rooms, subs int, histBytes int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, rm := range s.rooms {
		subs += len(rm.subs)
	}
	return len(s.rooms), subs, s.histBytes
}

func main() {
	listen := flag.String("listen", defaultListen, "address to listen on (put a TLS reverse proxy in front)")
	version := flag.Bool("version", false, "print version and exit")
	flag.Parse()
	if *version {
		fmt.Println(serviceName, protocolVersion)
		return
	}
	if os.Getenv("GOMEMLIMIT") == "" {
		debug.SetMemoryLimit(640 << 20) // soft limit below the systemd MemoryMax
	}
	log.SetFlags(log.LstdFlags | log.LUTC)

	s := newServer(defaultLimits())
	srv := &http.Server{
		Handler:           s.handler(),
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       120 * time.Second,
		MaxHeaderBytes:    32 << 10,
	}
	srv.RegisterOnShutdown(s.closeAll)

	ln, err := net.Listen("tcp", *listen)
	if err != nil {
		log.Fatalf("listen: %v", err)
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	go s.janitor(ctx, 5*time.Minute)

	errc := make(chan error, 1)
	go func() { errc <- srv.Serve(ln) }()
	log.Printf("%s %s listening on %s", serviceName, protocolVersion, ln.Addr())

	select {
	case err := <-errc:
		if !errors.Is(err, http.ErrServerClosed) {
			log.Fatalf("serve: %v", err)
		}
	case <-ctx.Done():
		sctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = srv.Shutdown(sctx)
		log.Printf("shutdown complete")
	}
}
