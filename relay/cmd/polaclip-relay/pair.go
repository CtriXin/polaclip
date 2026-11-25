package main

import (
	"encoding/json"
	"mime"
	"net/url"
	"time"

	"polaclip-relay/internal/v3proto"
)

// Relay invite pairing slot (§7, §10.1). The relay never sees invite_token:
// it stores SHA-256(slot_token) and forwards commit / reveal / wait to the
// owner over SSE (`event: pair`), returning the owner's /respond as the
// joiner's HTTP response.

const (
	slotMaxRequests = 12 // §10.1: per-slot commit + reveal requests
	commitsPerIPMin = 10 // §7.1 anti-spam
	maxRespondBody  = 64 << 10
	maxPairStepBody = 4 << 10
)

type pairResp struct {
	status int
	body   []byte
}

type pairPending struct {
	ch chan pairResp // buffered 1
}

type pairSlot struct {
	sid      string
	hash     []byte // SHA-256(slot_token)
	expires  time.Time
	commits  int
	requests int
	waiting  map[string]bool // session_id with an in-flight wait
	pending  map[string]*pairPending
	closed   chan struct{}
}

func (sl *pairSlot) close() {
	select {
	case <-sl.closed:
	default:
		close(sl.closed)
	}
}

// ---------------------------------------------------------------- owner: open / close

type slotOpenBody struct {
	Sid           string `json:"sid"`
	SlotTokenHash string `json:"slot_token_hash"`
	ExpiresIn     int    `json:"expires_in"`
}

func (s *server) handleSlotOpen(q *req) {
	if !s.authenticate(q, authOpts{owner: true, maxBody: maxSmallBody}) {
		return
	}
	var b slotOpenBody
	if !strictBody(q, &b) {
		return
	}
	_, e1 := v3proto.DecodeB64u(b.Sid, 16)
	hash, e2 := v3proto.DecodeB64u(b.SlotTokenHash, 32)
	if e1 != nil || e2 != nil || b.ExpiresIn < 1 || b.ExpiresIn > v3proto.PairWindowSecs || !hasFields(q.body, "sid", "slot_token_hash", "expires_in") {
		writeErr(q.w, 400, "bad_request")
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	rm := s.rooms[q.roomID]
	if rm == nil {
		writeErr(q.w, 403, "revoked")
		return
	}
	if int64(rm.activeDevices()) >= s.cfg.Limits.MaxDevicesPerRoom {
		writeQuota(q.w, "max_devices_per_room", 0)
		return
	}
	if rm.slot != nil {
		rm.slot.close() // one window per room; reopening replaces it
	}
	rm.slot = &pairSlot{sid: b.Sid, hash: hash, expires: s.now().Add(time.Duration(b.ExpiresIn) * time.Second),
		waiting: map[string]bool{}, pending: map[string]*pairPending{}, closed: make(chan struct{})}
	writeJSON(q.w, 201, map[string]any{"sid": b.Sid, "expires_in": b.ExpiresIn})
}

func (s *server) handleSlotClose(q *req, sid string) {
	if !s.authenticate(q, authOpts{owner: true}) {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	rm := s.rooms[q.roomID]
	if rm == nil || rm.slot == nil || rm.slot.sid != sid {
		writeErr(q.w, 404, "not_found")
		return
	}
	rm.slot.close()
	rm.slot = nil
	writeJSON(q.w, 200, map[string]any{"closed": true})
}

// ---------------------------------------------------------------- joiner: commit / reveal / wait

type commitBody struct {
	V        int    `json:"v"`
	Commit   string `json:"commit"`
	Name     string `json:"name"`
	Platform string `json:"platform"`
	Mode     string `json:"mode"`
}

type revealBody struct {
	SessionID string `json:"session_id"`
	EJ        string `json:"EJ"`
	NJ        string `json:"nJ"`
	ProofJ    string `json:"proof_J"`
}

type respondBody struct {
	ReqID  string          `json:"req_id"`
	Status int             `json:"status"`
	Body   json.RawMessage `json:"body"`
}

var respondStatuses = map[int]bool{200: true, 202: true, 400: true, 401: true, 403: true, 404: true, 410: true, 429: true}

// liveSlotLocked returns the room's slot if sid matches and it has not expired.
func (s *server) liveSlotLocked(rm *room, sid string) *pairSlot {
	if rm == nil || rm.slot == nil || rm.slot.sid != sid {
		return nil
	}
	if !s.now().Before(rm.slot.expires) {
		rm.slot.close()
		rm.slot = nil
		return nil
	}
	return rm.slot
}

func (s *server) handlePair(q *req, sid, step string) {
	if step == "respond" {
		if q.r.Method != "POST" {
			writeErr(q.w, 405, "method")
			return
		}
		s.handlePairRespond(q, sid)
		return
	}
	method := map[string]string{"commit": "POST", "reveal": "POST", "wait": "GET"}[step]
	if method == "" {
		writeErr(q.w, 404, "not_found")
		return
	}
	if q.r.Method != method {
		writeErr(q.w, 405, "method")
		return
	}
	// §7.1: missing / wrong slot token or unknown sid → 404, indistinguishable
	// from a closed window, consuming no quota. No device signature headers.
	tok, err := v3proto.DecodeB64u(q.r.Header.Get(v3proto.HdrSlotToken), 32)
	s.mu.Lock()
	rm := s.rooms[q.roomID]
	sl := s.liveSlotLocked(rm, sid)
	if err != nil || sl == nil || !v3proto.Equal(v3proto.SHA256(tok), sl.hash) {
		s.mu.Unlock()
		writeErr(q.w, 404, "not_found")
		return
	}
	if step != "wait" && sl.requests >= slotMaxRequests {
		s.mu.Unlock()
		writeErr(q.w, 429, "pair_quota")
		return
	}
	if step == "commit" {
		k := ipKey(s.clientIP(q.r))
		ts := pruneWindow(s.ipCommits[k], s.now(), time.Minute)
		if len(ts) >= commitsPerIPMin {
			s.ipCommits[k] = ts
			s.mu.Unlock()
			q.w.Header().Set("Retry-After", "60")
			writeErr(q.w, 429, "rate_limited")
			return
		}
		s.ipCommits[k] = append(ts, s.now())
	}
	s.mu.Unlock()

	var fwd []byte
	var waitSession string
	switch step {
	case "commit", "reveal":
		if q.rawQuery != "" {
			writeErr(q.w, 400, "bad_request")
			return
		}
		if mt, _, err := mime.ParseMediaType(q.r.Header.Get("Content-Type")); err != nil || mt != "application/json" {
			writeErr(q.w, 415, "unsupported_media_type")
			return
		}
		body, ok := s.readBody(q, maxPairStepBody)
		if !ok {
			return
		}
		q.body = body
		if step == "commit" {
			var b commitBody
			if !strictBody(q, &b) {
				return
			}
			_, ec := v3proto.DecodeB64u(b.Commit, 32)
			if b.V != 3 || ec != nil || b.Name == "" || len(b.Name) > v3proto.MaxPairName || !v3proto.Platforms[b.Platform] ||
				b.Mode != "invite" || !hasFields(body, "v", "commit", "name", "platform", "mode") {
				writeErr(q.w, 400, "bad_request") // relay pairing is invite-only (§7.2)
				return
			}
		} else {
			var b revealBody
			if !strictBody(q, &b) {
				return
			}
			_, e1 := v3proto.DecodeB64u(b.SessionID, 16)
			_, e2 := v3proto.DecodeB64u(b.EJ, 65)
			_, e3 := v3proto.DecodeB64u(b.NJ, 16)
			_, e4 := v3proto.DecodeB64u(b.ProofJ, 32)
			if e1 != nil || e2 != nil || e3 != nil || e4 != nil {
				writeErr(q.w, 400, "bad_request")
				return
			}
		}
		fwd = body
	case "wait":
		v, err := url.ParseQuery(q.rawQuery)
		waitSession = v.Get("session_id")
		if _, e := v3proto.DecodeB64u(waitSession, 16); err != nil || e != nil || len(v) != 1 {
			writeErr(q.w, 400, "bad_request")
			return
		}
		fwd, _ = json.Marshal(map[string]string{"session_id": waitSession})
	}

	// Re-check the slot, charge quota, and forward to the owner.
	s.mu.Lock()
	rm = s.rooms[q.roomID]
	sl = s.liveSlotLocked(rm, sid)
	if sl == nil {
		s.mu.Unlock()
		writeErr(q.w, 404, "not_found")
		return
	}
	owner := rm.subs[rm.ownerID]
	if owner == nil {
		s.mu.Unlock()
		q.w.Header().Set("Retry-After", "5")
		writeErr(q.w, 503, "owner_offline")
		return
	}
	switch step {
	case "commit":
		if sl.commits >= v3proto.CommitQuota {
			s.mu.Unlock()
			writeErr(q.w, 429, "pair_quota")
			return
		}
		sl.commits++ // consumed whatever happens next (§7.1)
		sl.requests++
	case "reveal":
		if sl.requests >= slotMaxRequests {
			s.mu.Unlock()
			writeErr(q.w, 429, "pair_quota")
			return
		}
		sl.requests++
	case "wait":
		if sl.waiting[waitSession] {
			s.mu.Unlock()
			writeErr(q.w, 429, "pair_quota")
			return
		}
		sl.waiting[waitSession] = true
	}
	reqID := randB64u(12)
	p := &pairPending{ch: make(chan pairResp, 1)}
	sl.pending[reqID] = p
	owner.send(sseJSON("pair", map[string]any{"sid": sid, "step": step, "req_id": reqID, "body": json.RawMessage(fwd)}))
	closed := sl.closed
	s.mu.Unlock()

	defer func() {
		s.mu.Lock()
		delete(sl.pending, reqID)
		if step == "wait" {
			delete(sl.waiting, waitSession)
		}
		s.mu.Unlock()
	}()
	timer := time.NewTimer(s.cfg.Guard.PairTimeout)
	defer timer.Stop()
	select {
	case r := <-p.ch:
		writeRaw(q.w, r.status, r.body)
	case <-closed:
		// If the owner delivered the grant just before closing the slot, never drop it.
		select {
		case r := <-p.ch:
			writeRaw(q.w, r.status, r.body)
		default:
			writeErr(q.w, 404, "not_found")
		}
	case <-timer.C:
		select {
		case r := <-p.ch:
			writeRaw(q.w, r.status, r.body)
		default:
			writeErr(q.w, 504, "owner_timeout")
		}
	case <-q.r.Context().Done():
	}
}

// handlePairRespond: owner delivers the answer to one forwarded request.
func (s *server) handlePairRespond(q *req, sid string) {
	if !s.authenticate(q, authOpts{owner: true, maxBody: maxRespondBody}) {
		return
	}
	var b respondBody
	if !strictBody(q, &b) {
		return
	}
	if b.ReqID == "" || !respondStatuses[b.Status] || len(b.Body) == 0 || b.Body[0] != '{' || !json.Valid(b.Body) {
		writeErr(q.w, 400, "bad_request")
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	rm := s.rooms[q.roomID]
	if rm == nil || rm.slot == nil || rm.slot.sid != sid {
		writeErr(q.w, 404, "not_found")
		return
	}
	p := rm.slot.pending[b.ReqID]
	if p == nil {
		writeErr(q.w, 404, "no_request")
		return
	}
	delete(rm.slot.pending, b.ReqID)
	select {
	case p.ch <- pairResp{b.Status, append([]byte(nil), b.Body...)}:
	default:
	}
	writeJSON(q.w, 200, map[string]any{"ok": true})
}
