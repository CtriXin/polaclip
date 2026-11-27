package main

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"polaclip-relay/internal/v3proto"
)

type server struct {
	cfg        Config
	now        func() time.Time
	bootID     string // 6 random bytes, b64u (8 chars): history ids "<boot>:<n>"
	instanceID string // relay process instance (SSE ready)
	nonces     *v3proto.NonceCache

	mu            sync.Mutex
	rooms         map[string]*room
	pairCodes     map[string]*pairCodeEntry // normalized 8-char short code -> pair_uri (memory only, ≤120 s)
	tempSessions  map[string]*tempSession
	tempCodes     map[string]*tempSession
	ipRooms       map[string][]time.Time // rooms_per_ip_hour (accepted signed room/init)
	ipCommits     map[string][]time.Time // §7.1 per-IP commit limiter
	ipCodes       map[string][]time.Time // per-IP short-code lookup limiter
	ipTempCreates map[string][]time.Time
	ipTempJoins   map[string][]time.Time
	globalBytes   int64
	dirty         bool // lastActive changed since last persist
	closed        bool

	inflight atomic.Int64
}

func randB64u(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return v3proto.B64u(b)
}

func newServer(cfg Config, now func() time.Time) (*server, error) {
	s := &server{cfg: cfg, now: now, bootID: randB64u(6), instanceID: randB64u(8), nonces: v3proto.NewNonceCache(),
		rooms: map[string]*room{}, pairCodes: map[string]*pairCodeEntry{},
		tempSessions: map[string]*tempSession{}, tempCodes: map[string]*tempSession{},
		ipRooms: map[string][]time.Time{}, ipCommits: map[string][]time.Time{}, ipCodes: map[string][]time.Time{},
		ipTempCreates: map[string][]time.Time{}, ipTempJoins: map[string][]time.Time{}}
	if err := s.loadState(); err != nil {
		return nil, err
	}
	return s, nil
}

// ---------------------------------------------------------------- responses

func setCommon(w http.ResponseWriter) {
	h := w.Header()
	h.Set("Cache-Control", "no-store")
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("Referrer-Policy", "no-referrer")
}

func writeRaw(w http.ResponseWriter, status int, body []byte) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Content-Length", strconv.Itoa(len(body)))
	w.WriteHeader(status)
	_, _ = w.Write(body)
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	b, err := json.Marshal(v)
	if err != nil {
		status, b = 500, []byte(`{"error":"internal"}`)
	}
	writeRaw(w, status, b)
}

func writeErr(w http.ResponseWriter, status int, code string) {
	b, _ := json.Marshal(map[string]string{"error": code})
	writeRaw(w, status, b)
}

// writeQuota writes the exact §10.5.2 body; retryAfter > 0 adds Retry-After.
func writeQuota(w http.ResponseWriter, limit string, retryAfter int) {
	if retryAfter > 0 {
		w.Header().Set("Retry-After", strconv.Itoa(retryAfter))
	}
	writeRaw(w, http.StatusTooManyRequests, []byte(`{"error":"quota","limit":"`+limit+`"}`))
}

// ---------------------------------------------------------------- routing

// splitTarget returns the on-the-wire path (§5.1: signed verbatim) and raw query.
func splitTarget(r *http.Request) (string, string) {
	p := r.RequestURI
	if i := strings.IndexByte(p, '?'); i >= 0 {
		p = p[:i]
	}
	if !strings.HasPrefix(p, "/") { // absolute-form request target
		p = r.URL.EscapedPath()
	}
	return p, r.URL.RawQuery
}

func (s *server) handler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { s.serve(w, r, false) })
}

// adminHandler serves the optional loopback-only -admin-listen listener.
func (s *server) adminHandler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { s.serve(w, r, true) })
}

func (s *server) serve(w http.ResponseWriter, r *http.Request, adminOnly bool) {
	setCommon(w)
	defer func() {
		if v := recover(); v != nil {
			if v == http.ErrAbortHandler {
				panic(v)
			}
			log.Printf("panic: %v", v)
			writeErr(w, 500, "internal")
		}
	}()
	path, rawQuery := splitTarget(r)
	if bp := s.cfg.BasePath; bp != "" {
		if !strings.HasPrefix(path, bp+"/") {
			writeErr(w, 404, "not_found")
			return
		}
		path = path[len(bp):]
	}
	if strings.HasPrefix(path, "/admin/") {
		s.handleAdmin(w, r, path, rawQuery)
		return
	}
	if adminOnly {
		writeErr(w, 404, "not_found")
		return
	}
	if path == "/api/health" {
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			writeErr(w, 405, "method")
			return
		}
		s.handleHealth(w)
		return
	}
	if strings.HasPrefix(path, "/api/temp") {
		s.serveTemp(w, r, path)
		return
	}
	if strings.HasPrefix(path, "/api/pair/code/") {
		if r.Method != http.MethodGet {
			writeErr(w, 405, "method")
			return
		}
		s.handlePairCodeLookup(w, r, strings.TrimPrefix(path, "/api/pair/code/"))
		return
	}
	parts := strings.Split(path, "/")
	// "", "r", room, "api", rest...
	if len(parts) < 5 || parts[0] != "" || parts[1] != "r" || parts[3] != "api" || !v3proto.IsHex32(parts[2]) {
		writeErr(w, 404, "not_found")
		return
	}
	roomID, rest := parts[2], parts[4:]
	rq := &req{w: w, r: r, path: path, rawQuery: rawQuery, roomID: roomID}
	route := strings.Join(rest, "/")
	m := r.Method
	switch {
	case route == "room/init" && m == "POST":
		s.handleRoomInit(rq)
	case route == "devices" && m == "GET":
		s.handleDevices(rq)
	case route == "devices/enroll" && m == "POST":
		s.handleEnroll(rq)
	case route == "devices/member-enroll" && m == "POST":
		s.handleMemberEnroll(rq)
	case route == "devices/kick" && m == "POST":
		s.handleKick(rq)
	case route == "devices/leave" && m == "POST":
		s.handleLeave(rq)
	case route == "epoch" && m == "POST":
		s.handleEpoch(rq)
	case route == "mailbox" && m == "GET":
		s.handleMailboxGet(rq)
	case route == "mailbox" && m == "POST":
		s.handleMailboxPost(rq)
	case route == "mailbox/ack" && m == "POST":
		s.handleMailboxAck(rq)
	case route == "clip" && m == "POST":
		s.handlePostClip(rq)
	case route == "clip" && m == "GET":
		s.handleGetClip(rq)
	case route == "history" && m == "GET":
		s.handleHistory(rq)
	case len(rest) == 3 && rest[0] == "history" && rest[2] == "raw" && m == "GET":
		s.handleHistoryRaw(rq, rest[1])
	case route == "events" && m == "GET":
		s.handleEvents(rq)
	case route == "pair/slots" && m == "POST":
		s.handleSlotOpen(rq)
	case route == "pair/member/slots" && m == "POST":
		s.handleMemberSlotOpen(rq)
	case len(rest) == 3 && rest[0] == "pair" && rest[1] == "slots" && m == "DELETE":
		s.handleSlotClose(rq, rest[2])
	case len(rest) == 4 && rest[0] == "pair" && rest[1] == "member" && rest[2] == "slots" && m == "DELETE":
		s.handleMemberSlotClose(rq, rest[3])
	case len(rest) == 3 && rest[0] == "pair" && rest[1] != "slots":
		s.handlePair(rq, rest[1], rest[2])
	default:
		// Includes the rc2 routes withdrawn by N1 (devices/role, owner/rotate,
		// registry) and every v2 route.
		writeErr(w, 404, "not_found")
	}
}

type healthLimits struct {
	MaxTextBytes      int64 `json:"max_text_bytes"`
	MaxImageBytes     int64 `json:"max_image_bytes"`
	MaxDevicesPerRoom int64 `json:"max_devices_per_room"`
	MaxClipsPerMin    int64 `json:"max_clips_per_min"`
	MaxBytesPerDay    int64 `json:"max_bytes_per_day"`
	HistoryTTLSeconds int64 `json:"history_ttl_seconds"`
}

var healthFeatures = []string{"rooms", "e2ee_only", "hmac_auth", "device_registry", "key_epoch", "mailbox",
	"pair_slot", "member_invite", "pair_code", "lan_hint", "target_device_id", "ephemeral", "quota", "temp_session"}

func (s *server) handleHealth(w http.ResponseWriter) {
	l := s.cfg.Limits
	ts := s.now().Unix()
	writeJSON(w, 200, struct {
		OK       bool         `json:"ok"`
		Service  string       `json:"service"`
		Protocol int          `json:"protocol"`
		Ts       int64        `json:"ts"`
		ServerTs int64        `json:"server_ts"`
		Rooms    string       `json:"rooms"`
		Profile  string       `json:"profile"`
		Limits   healthLimits `json:"limits"`
		Features []string     `json:"features"`
	}{true, serviceName, 3, ts, ts, s.cfg.Rooms, s.cfg.Profile,
		healthLimits{l.MaxTextBytes, l.MaxImageBytes, l.MaxDevicesPerRoom, l.MaxClipsPerMin, l.MaxBytesPerDay, l.HistoryTTLSeconds},
		healthFeatures})
}

// ---------------------------------------------------------------- request auth (§5.2)

type req struct {
	w        http.ResponseWriter
	r        *http.Request
	path     string // base-stripped, signed path
	rawQuery string
	roomID   string

	hdr  v3proto.AuthHeaders
	body []byte
	dev  string // authenticated device id
}

type authOpts struct {
	owner   bool  // owner operation: X-Pola-Owner-Sig + registered owner
	maxBody int64 // 0 = no body allowed
	// preBody runs after steps 1–4 (headers, ts, nonce, device) and before
	// any body byte is read; it may reject the request.
	preBody func() bool
}

func (s *server) staleTs(q *req) {
	q.w.Header().Set(v3proto.HdrServerTs, strconv.FormatInt(s.now().Unix(), 10))
	writeErr(q.w, 401, "stale_ts")
}

// authenticate runs §5.2 in order. On failure it has written the response.
func (s *server) authenticate(q *req, o authOpts) bool {
	h, err := v3proto.ParseAuthHeaders(q.r.Header, true)
	if err != nil {
		writeErr(q.w, 401, "auth")
		return false
	}
	q.hdr = h
	if !v3proto.SkewOK(h.Ts, s.now()) {
		s.staleTs(q)
		return false
	}
	s.mu.Lock()
	rm := s.rooms[q.roomID]
	var key, ownerKey []byte
	revoked, isOwner := false, false
	if rm != nil {
		if _, revoked = rm.revoked[h.Device]; !revoked {
			if d := rm.devices[h.Device]; d != nil {
				key = d.authKey
				isOwner = h.Device == rm.ownerID
				ownerKey = rm.ownerAuth
			}
		}
	}
	s.mu.Unlock()
	switch {
	case revoked:
		writeErr(q.w, 403, "revoked")
		return false
	case key == nil: // unknown room or device: indistinguishable from a bad signature
		writeErr(q.w, 401, "auth")
		return false
	case o.owner && (!isOwner || h.OwnerSig == nil):
		writeErr(q.w, 403, "owner_required")
		return false
	}
	scope := q.roomID + ":" + h.Device
	ok, full := s.nonces.Reserve(scope, h.Nonce, s.now())
	if full {
		q.w.Header().Set("Retry-After", strconv.Itoa(v3proto.NonceTTLSeconds))
		writeErr(q.w, 429, "rate_limited")
		return false
	}
	if !ok {
		writeErr(q.w, 401, "auth") // replayed nonce
		return false
	}
	release := func() { s.nonces.Release(scope, h.Nonce) }
	if o.preBody != nil && !o.preBody() {
		release()
		return false
	}
	body, ok := s.readBody(q, o.maxBody)
	if !ok {
		release()
		return false
	}
	canon := v3proto.Canonical(v3proto.LabelReq, q.r.Method, q.path, q.rawQuery, h.Device, h.Ts, h.Nonce, body)
	if !v3proto.Equal(v3proto.HMAC(key, canon), h.Sig) {
		release()
		writeErr(q.w, 401, "auth")
		return false
	}
	if o.owner {
		oc := v3proto.Canonical(v3proto.LabelOwner, q.r.Method, q.path, q.rawQuery, h.Device, h.Ts, h.Nonce, body)
		if !v3proto.Equal(v3proto.HMAC(ownerKey, oc), h.OwnerSig) {
			release()
			writeErr(q.w, 403, "owner_required")
			return false
		}
	}
	q.body, q.dev = body, h.Device
	s.mu.Lock()
	if rm := s.rooms[q.roomID]; rm != nil {
		rm.lastActive = s.now()
		s.dirty = true
	}
	s.mu.Unlock()
	return true
}

// readBody reads exactly Content-Length bytes (§5.2 step 5). maxBody 0 means
// the request must not carry a body.
func (s *server) readBody(q *req, maxBody int64) ([]byte, bool) {
	cl := q.r.ContentLength
	if maxBody == 0 {
		if cl > 0 {
			writeErr(q.w, 400, "bad_request")
			return nil, false
		}
		return nil, true
	}
	if cl < 0 {
		writeErr(q.w, 400, "bad_request") // Content-Length required
		return nil, false
	}
	if cl > s.cfg.Guard.MaxBody || cl > maxBody {
		writeErr(q.w, 413, "too_large")
		return nil, false
	}
	if s.inflight.Add(cl) > s.cfg.Guard.MaxInflight {
		s.inflight.Add(-cl)
		q.w.Header().Set("Retry-After", "5")
		writeErr(q.w, 503, "busy")
		return nil, false
	}
	defer s.inflight.Add(-cl)
	_ = http.NewResponseController(q.w).SetReadDeadline(time.Now().Add(s.cfg.Guard.BodyReadTimeout))
	buf := make([]byte, cl)
	if _, err := io.ReadFull(q.r.Body, buf); err != nil {
		writeErr(q.w, 400, "bad_request")
		return nil, false
	}
	_ = http.NewResponseController(q.w).SetReadDeadline(time.Time{})
	return buf, true
}

// strictBody decodes q.body into v with S11 semantics.
func strictBody(q *req, v any) bool {
	if err := v3proto.DecodeStrict(q.body, v); err != nil {
		if errors.Is(err, v3proto.ErrUnknownField) {
			writeErr(q.w, 400, "unknown_field")
		} else {
			writeErr(q.w, 400, "bad_request")
		}
		return false
	}
	return true
}

// hasFields reports whether every key is present at the top level of body.
func hasFields(body []byte, keys ...string) bool {
	var m map[string]json.RawMessage
	if json.Unmarshal(body, &m) != nil {
		return false
	}
	for _, k := range keys {
		if _, ok := m[k]; !ok {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------- client IP (§10.5.2)

func (s *server) clientIP(r *http.Request) netip.Addr {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	ip, err := netip.ParseAddr(host)
	if err != nil {
		return netip.Addr{}
	}
	ip = ip.Unmap()
	if s.trusted(ip) {
		hops := strings.Split(strings.Join(r.Header.Values("X-Forwarded-For"), ","), ",")
		for i := len(hops) - 1; i >= 0; i-- {
			h, err := netip.ParseAddr(strings.TrimSpace(hops[i]))
			if err != nil {
				break
			}
			h = h.Unmap()
			if !s.trusted(h) {
				return h
			}
		}
	}
	return ip
}

func (s *server) trusted(ip netip.Addr) bool {
	for _, p := range s.cfg.TrustedProxy {
		if p.Contains(ip) {
			return true
		}
	}
	return false
}

// ipKey buckets IPv6 by /56 so rotating /64 SLAAC addresses share a quota.
func ipKey(ip netip.Addr) string {
	ip = ip.Unmap()
	if ip.Is6() {
		p, _ := ip.Prefix(56)
		return p.String()
	}
	return ip.String()
}

// windowCount prunes ts older than window and returns the remaining slice.
func pruneWindow(ts []time.Time, now time.Time, window time.Duration) []time.Time {
	i := 0
	for i < len(ts) && now.Sub(ts[i]) >= window {
		i++
	}
	return ts[i:]
}

func retryAfter(oldest, now time.Time, window time.Duration) int {
	ra := int((window - now.Sub(oldest) + time.Second - 1) / time.Second)
	if ra < 1 {
		ra = 1
	}
	return ra
}
