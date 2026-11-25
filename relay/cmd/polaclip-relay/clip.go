package main

import (
	"encoding/json"
	"mime"
	"strconv"
	"strings"
	"time"

	"polaclip-relay/internal/v3proto"
)

// clipItem is one accepted envelope (memory only, never logged or persisted).
type clipItem struct {
	id        string // "<boot>:<n>"
	n         int64
	created   time.Time
	epoch     uint32
	sender    string
	target    string
	ephemeral bool
	full      []byte // envelope + id + created_at
	meta      []byte // same without ciphertext
}

func (c *clipItem) wire(meta bool) []byte {
	if meta {
		return c.meta
	}
	return c.full
}

func (c *clipItem) cost() int64 { return int64(len(c.full)+len(c.meta)) + 256 }

// metaEnvelope is the §10.4 meta=1 / history form (no ciphertext).
type metaEnvelope struct {
	V              int    `json:"v"`
	Kind           string `json:"kind"`
	Alg            string `json:"alg"`
	RoomID         string `json:"room_id"`
	KeyEpoch       uint32 `json:"key_epoch"`
	SenderDeviceID string `json:"sender_device_id"`
	InstanceID     string `json:"instance_id"`
	Seq            uint64 `json:"seq"`
	Ts             int64  `json:"ts"`
	MetaKind       string `json:"meta_kind"`
	Ephemeral      bool   `json:"ephemeral"`
	TTLSeconds     int    `json:"ttl_seconds"`
	TargetDeviceID string `json:"target_device_id"`
	Nonce          string `json:"nonce"`
	ID             string `json:"id"`
	CreatedAt      string `json:"created_at"`
}

func newClipItem(e *v3proto.Envelope, id string, n int64, now time.Time) *clipItem {
	created := now.UTC().Format(time.RFC3339)
	env := e.Marshal()
	suffix, _ := json.Marshal(struct {
		ID        string `json:"id"`
		CreatedAt string `json:"created_at"`
	}{id, created})
	full := make([]byte, 0, len(env)+len(suffix))
	full = append(full, env[:len(env)-1]...)
	full = append(full, ',')
	full = append(full, suffix[1:]...)
	meta, _ := json.Marshal(metaEnvelope{e.V, e.Kind, e.Alg, e.RoomID, e.KeyEpoch, e.SenderDeviceID, e.InstanceID, e.Seq,
		e.Ts, e.MetaKind, e.Ephemeral, e.TTLSeconds, e.TargetDeviceID, e.Nonce, id, created})
	return &clipItem{id: id, n: n, created: now, epoch: e.KeyEpoch, sender: e.SenderDeviceID, target: e.TargetDeviceID,
		ephemeral: e.Ephemeral, full: full, meta: meta}
}

// ---------------------------------------------------------------- quotas (§10.5.2)

type roomQuota struct {
	clips   []time.Time // accepted POST /clip in the last 60 s
	bytes   []byteMark  // accepted ciphertext bytes in the last 24 h (minute buckets)
	byteSum int64
}

type byteMark struct {
	minute time.Time
	n      int64
}

func (q *roomQuota) prune(now time.Time) {
	q.clips = pruneWindow(q.clips, now, time.Minute)
	i := 0
	for i < len(q.bytes) && now.Sub(q.bytes[i].minute) >= 24*time.Hour {
		q.byteSum -= q.bytes[i].n
		i++
	}
	q.bytes = q.bytes[i:]
}

func (q *roomQuota) add(now time.Time, n int64) {
	q.clips = append(q.clips, now)
	m := now.Truncate(time.Minute)
	if k := len(q.bytes); k > 0 && q.bytes[k-1].minute.Equal(m) {
		q.bytes[k-1].n += n
	} else {
		q.bytes = append(q.bytes, byteMark{m, n})
	}
	q.byteSum += n
}

// ---------------------------------------------------------------- POST /clip (§4.5)

// envelopeSlack bounds the JSON outside the ciphertext for the Content-Length pre-check.
const envelopeSlack = 2048

func b64uLen(n int64) int64 { return (n*4 + 2) / 3 }

func (s *server) handlePostClip(q *req) {
	l := s.cfg.Limits
	pre := func() bool {
		ct := q.r.Header.Get("Content-Type")
		mt, _, err := mime.ParseMediaType(ct)
		switch {
		case err == nil && mt == "application/json":
		case err == nil && (mt == "text/plain" || strings.HasPrefix(mt, "image/")):
			writeErr(q.w, 422, "e2ee_required") // v2 bare plaintext bodies
			return false
		default:
			writeErr(q.w, 415, "unsupported_media_type")
			return false
		}
		// §10.5.2: oversize requests are rejected before being read into memory.
		big, field := l.MaxImageBytes, "max_image_bytes"
		if l.MaxTextBytes > big {
			big, field = l.MaxTextBytes, "max_text_bytes"
		}
		if cl := q.r.ContentLength; cl > b64uLen(big+v3proto.EnvelopeOverhead)+envelopeSlack && cl <= s.cfg.Guard.MaxBody {
			writeQuota(q.w, field, 0)
			return false
		}
		return true
	}
	if !s.authenticate(q, authOpts{maxBody: s.cfg.Guard.MaxBody, preBody: pre}) {
		return
	}
	var top map[string]json.RawMessage
	if json.Unmarshal(q.body, &top) != nil || top == nil {
		writeErr(q.w, 400, "bad_request")
		return
	}
	var kind string
	if raw, ok := top["kind"]; !ok || json.Unmarshal(raw, &kind) != nil {
		writeErr(q.w, 400, "bad_request")
		return
	}
	if kind != "e2ee" {
		writeErr(q.w, 422, "e2ee_required") // no plaintext path of any kind
		return
	}
	var e v3proto.Envelope
	if !strictBody(q, &e) {
		return
	}
	for _, f := range v3proto.EnvelopeFields {
		if _, ok := top[f]; !ok {
			writeErr(q.w, 400, "bad_request")
			return
		}
	}
	if e.Validate() != nil || e.RoomID != q.roomID {
		writeErr(q.w, 400, "bad_request")
		return
	}
	if e.SenderDeviceID != q.dev {
		writeErr(q.w, 403, "sender_mismatch")
		return
	}
	ctLen := int64(v3proto.B64uDecodedLen(e.Ciphertext))

	s.mu.Lock()
	defer s.mu.Unlock()
	rm := s.rooms[q.roomID]
	if rm == nil || rm.devices[q.dev] == nil {
		writeErr(q.w, 403, "revoked")
		return
	}
	if e.KeyEpoch != rm.epoch {
		writeJSON(q.w, 409, map[string]any{"error": "stale_epoch", "epoch": rm.epoch})
		return
	}
	limit, field := l.MaxTextBytes, "max_text_bytes"
	if e.MetaKind == "image" {
		limit, field = l.MaxImageBytes, "max_image_bytes"
	}
	if ctLen > limit+v3proto.EnvelopeOverhead {
		writeQuota(q.w, field, 0)
		return
	}
	now := s.now()
	rm.quota.prune(now)
	if l.MaxClipsPerMin > 0 && int64(len(rm.quota.clips)) >= l.MaxClipsPerMin {
		writeQuota(q.w, "max_clips_per_min", retryAfter(rm.quota.clips[0], now, time.Minute))
		return
	}
	if l.MaxBytesPerDay > 0 && rm.quota.byteSum+ctLen > l.MaxBytesPerDay {
		ra := 3600
		if len(rm.quota.bytes) > 0 {
			ra = retryAfter(rm.quota.bytes[0].minute, now, 24*time.Hour)
		}
		writeQuota(q.w, "max_bytes_per_day", ra)
		return
	}
	rm.quota.add(now, ctLen)
	rm.nextN++
	id := s.bootID + ":" + strconv.FormatInt(rm.nextN, 10)
	c := newClipItem(&e, id, rm.nextN, now)

	delivered := 0
	for dev, sb := range rm.subs {
		if dev == q.dev || (c.target != "" && dev != c.target) {
			continue
		}
		if sb.send(sseFrame("clip", c.wire(sb.meta))) {
			delivered++
		}
	}
	if !c.ephemeral && c.target == "" {
		s.storeHistoryLocked(rm, c)
	}
	writeJSON(q.w, 200, map[string]any{"id": id, "delivered": delivered})
}

// storeHistoryLocked appends a shared, non-ephemeral clip, evicting FIFO.
func (s *server) storeHistoryLocked(rm *room, c *clipItem) {
	g := s.cfg.Guard
	rm.history = append(rm.history, c)
	rm.histBytes += c.cost()
	s.globalBytes += c.cost()
	for len(rm.history) > g.MaxHistItems || (rm.histBytes > g.MaxRoomBytes && len(rm.history) > 1) {
		s.dropOldestLocked(rm)
	}
	for s.globalBytes > g.MaxGlobalBytes {
		var victim *room
		for _, r := range s.rooms {
			if len(r.history) > 0 && (victim == nil || r.history[0].created.Before(victim.history[0].created)) {
				victim = r
			}
		}
		if victim == nil {
			break
		}
		s.dropOldestLocked(victim)
	}
}

func (s *server) dropOldestLocked(rm *room) {
	c := rm.history[0]
	rm.history[0] = nil
	rm.history = rm.history[1:]
	rm.histBytes -= c.cost()
	s.globalBytes -= c.cost()
}

func (s *server) clearHistoryLocked(rm *room) {
	for len(rm.history) > 0 {
		s.dropOldestLocked(rm)
	}
}

// purgeHistoryLocked removes entries older than history_ttl_seconds (§10.5.2:
// expired entries are deleted from memory, not hidden) and stale-epoch items.
func (s *server) purgeHistoryLocked(rm *room) {
	ttl := time.Duration(s.cfg.Limits.HistoryTTLSeconds) * time.Second
	now := s.now()
	for len(rm.history) > 0 {
		c := rm.history[0]
		if c.epoch == rm.epoch && (ttl == 0 || now.Sub(c.created) < ttl) {
			break
		}
		s.dropOldestLocked(rm)
	}
	// stale epochs can only sit at the head (epoch is monotonic), but be thorough
	kept := rm.history[:0]
	for _, c := range rm.history {
		if c.epoch == rm.epoch {
			kept = append(kept, c)
		} else {
			rm.histBytes -= c.cost()
			s.globalBytes -= c.cost()
		}
	}
	rm.history = kept
}

// catchUpLocked implements `since=<boot>:<n>` (§10.2): same boot → newer
// items; other boot or malformed → everything inside the catch-up window.
func (s *server) catchUpLocked(rm *room, since, dev string) []*clipItem {
	if since == "" {
		return nil
	}
	var after int64 = -1
	if b, n, ok := strings.Cut(since, ":"); ok && b == s.bootID {
		if v, err := strconv.ParseInt(n, 10, 64); err == nil {
			after = v
		}
	}
	now := s.now()
	var out []*clipItem
	for _, c := range rm.history {
		if c.sender == dev {
			continue
		}
		if after >= 0 {
			if c.n > after {
				out = append(out, c)
			}
		} else if now.Sub(c.created) < s.cfg.Guard.CatchUpWindow {
			out = append(out, c)
		}
	}
	return out
}

// GET /clip: latest shared envelope (204 if none).
func (s *server) handleGetClip(q *req) {
	if !s.authenticate(q, authOpts{}) {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	rm := s.rooms[q.roomID]
	if rm == nil {
		writeErr(q.w, 403, "revoked")
		return
	}
	s.purgeHistoryLocked(rm)
	if len(rm.history) == 0 {
		q.w.WriteHeader(204)
		return
	}
	writeRaw(q.w, 200, rm.history[len(rm.history)-1].full)
}

// GET /history: shared envelopes newest first, without ciphertext.
func (s *server) handleHistory(q *req) {
	if !s.authenticate(q, authOpts{}) {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	rm := s.rooms[q.roomID]
	if rm == nil {
		writeErr(q.w, 403, "revoked")
		return
	}
	s.purgeHistoryLocked(rm)
	items := make([]json.RawMessage, 0, len(rm.history))
	for i := len(rm.history) - 1; i >= 0; i-- {
		items = append(items, rm.history[i].meta)
	}
	writeJSON(q.w, 200, map[string]any{"items": items, "epoch": rm.epoch})
}

// GET /history/{id}/raw: the full envelope, always application/json.
func (s *server) handleHistoryRaw(q *req, id string) {
	if !s.authenticate(q, authOpts{}) {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	rm := s.rooms[q.roomID]
	if rm == nil {
		writeErr(q.w, 403, "revoked")
		return
	}
	s.purgeHistoryLocked(rm)
	for _, c := range rm.history {
		if c.id == id {
			writeRaw(q.w, 200, c.full)
			return
		}
	}
	writeErr(q.w, 404, "not_found")
}
