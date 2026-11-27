package main

import (
	"crypto/rand"
	"crypto/subtle"
	"net/http"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"polaclip-relay/internal/v3proto"
)

const (
	tempCodeAlphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
	tempMinTTL       = 300 * time.Second
	tempMaxTTL       = 4 * time.Hour
	tempDefaultTTL   = 30 * time.Minute
	tempMaxMembers   = 8
	tempMaxClips     = 10
	tempClipOverhead = 4116
)

type tempSession struct {
	id            string
	code          string
	hostID        string
	hostPub       string
	hostName      string
	createdAt     time.Time
	expiresAt     time.Time
	members       map[string]*tempMember
	pendingGrants map[string]*tempKeyGrant
	recentClips   []tempClipRecord
	subs          map[*tempSub]struct{}
}

type tempMember struct {
	id       string
	token    string
	name     string
	platform string
	pub      string
	isHost   bool
	joinedAt time.Time
}

type tempKeyGrant struct {
	nonce     string
	sealedKey string
}

type tempClipRecord struct {
	id             string
	senderID       string
	senderName     string
	senderPlatform string
	metaKind       string
	nonce          string
	ciphertext     string
	createdAt      time.Time
}

type tempSub struct {
	memberID string
	ch       chan []byte
	done     chan struct{}
	once     sync.Once
}

func newTempSub(memberID string) *tempSub {
	return &tempSub{memberID: memberID, ch: make(chan []byte, 64), done: make(chan struct{})}
}

func (sub *tempSub) send(frame []byte) bool {
	select {
	case <-sub.done:
		return false
	default:
	}
	select {
	case sub.ch <- frame:
		return true
	default:
		sub.terminate()
		return false
	}
}

func (sub *tempSub) terminate() {
	sub.once.Do(func() { close(sub.done) })
}

type tempMemberView struct {
	MemberID string `json:"member_id"`
	Name     string `json:"name"`
	Platform string `json:"platform"`
	Pub      string `json:"pub,omitempty"`
	IsHost   bool   `json:"is_host"`
	Online   bool   `json:"online"`
	JoinedAt int64  `json:"joined_at"`
}

type tempCreateBody struct {
	TTLSeconds   int    `json:"ttl_seconds"`
	HostName     string `json:"host_name"`
	HostPlatform string `json:"host_platform"`
	HostPub      string `json:"host_pub"`
}

type tempCodeJoinBody struct {
	Name     string `json:"name"`
	Platform string `json:"platform"`
	Pub      string `json:"pub"`
}

type tempLinkJoinBody struct {
	Name     string `json:"name"`
	Platform string `json:"platform"`
}

type tempGrantBody struct {
	TargetMemberID string `json:"target_member_id"`
	Nonce          string `json:"nonce"`
	SealedKey      string `json:"sealed_key"`
}

type tempClipBody struct {
	V          int    `json:"v"`
	MetaKind   string `json:"meta_kind"`
	Nonce      string `json:"nonce"`
	Ciphertext string `json:"ciphertext"`
}

func normalizeTempCode(raw string) string {
	var b strings.Builder
	for _, r := range strings.ToUpper(raw) {
		if r == '-' || r == ' ' || r == '_' {
			continue
		}
		b.WriteRune(r)
	}
	return b.String()
}

func validTempCode(code string) bool {
	if len(code) != 6 {
		return false
	}
	for _, c := range code {
		if !strings.ContainsRune(tempCodeAlphabet, c) {
			return false
		}
	}
	return true
}

func formatTempCode(code string) string {
	if len(code) != 6 {
		return code
	}
	return code[:3] + "-" + code[3:]
}

func randomTempCode() string {
	b := make([]byte, 6)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	for i := range b {
		b[i] = tempCodeAlphabet[int(b[i])%len(tempCodeAlphabet)]
	}
	return string(b)
}

func validTempPublicKey(s string) bool {
	b, err := v3proto.DecodeB64u(s, 65)
	return err == nil && b[0] == 4
}

func validTempB64(s string, min, max int) bool {
	b, err := v3proto.DecodeB64u(s, -1)
	return err == nil && len(b) >= min && len(b) <= max
}

func validTempName(s string) bool {
	return s != "" && utf8.ValidString(s) && utf8.RuneCountInString(s) > 0 && len([]byte(s)) <= 48
}

func validTempPlatform(s string) bool {
	return s != "" && utf8.ValidString(s) && len([]rune(s)) <= 16
}

func clampTempTTL(seconds int) time.Duration {
	if seconds <= 0 {
		return tempDefaultTTL
	}
	d := time.Duration(seconds) * time.Second
	if d < tempMinTTL {
		return tempMinTTL
	}
	if d > tempMaxTTL {
		return tempMaxTTL
	}
	return d
}

func (s *server) tempRateLimitLocked(bucket map[string][]time.Time, key string, limit int, window time.Duration) bool {
	now := s.now()
	ts := pruneWindow(bucket[key], now, window)
	if len(ts) >= limit {
		bucket[key] = ts
		return false
	}
	bucket[key] = append(ts, now)
	return true
}

func (s *server) tempMembersLocked(sess *tempSession) []tempMemberView {
	out := make([]tempMemberView, 0, len(sess.members))
	ids := make([]string, 0, len(sess.members))
	for id := range sess.members {
		ids = append(ids, id)
	}
	sortStrings(ids)
	for _, id := range ids {
		m := sess.members[id]
		online := false
		for sub := range sess.subs {
			if sub.memberID == id {
				online = true
				break
			}
		}
		out = append(out, tempMemberView{MemberID: m.id, Name: m.name, Platform: m.platform,
			Pub: m.pub, IsHost: m.isHost, Online: online, JoinedAt: m.joinedAt.Unix()})
	}
	return out
}

func (s *server) tempBroadcastMembersLocked(sess *tempSession) {
	frame := sseJSON("members", map[string]any{"members": s.tempMembersLocked(sess)})
	for sub := range sess.subs {
		if !sub.send(frame) {
			delete(sess.subs, sub)
		}
	}
}

func (s *server) tempBroadcastLocked(sess *tempSession, event string, payload any, except string) {
	frame := sseJSON(event, payload)
	for sub := range sess.subs {
		if sub.memberID == except {
			continue
		}
		if !sub.send(frame) {
			delete(sess.subs, sub)
		}
	}
}

func (s *server) tempAuthLocked(r *http.Request, sess *tempSession) (*tempMember, bool) {
	id := r.Header.Get("X-Pola-Temp-Member")
	token := r.Header.Get("X-Pola-Temp-Token")
	m := sess.members[id]
	if m == nil || token == "" || subtle.ConstantTimeCompare([]byte(token), []byte(m.token)) != 1 {
		return nil, false
	}
	return m, true
}

func (s *server) tempSessionLocked(id string) (*tempSession, bool) {
	sess := s.tempSessions[id]
	if sess == nil || !s.now().Before(sess.expiresAt) {
		return nil, false
	}
	return sess, true
}

func (s *server) serveTemp(w http.ResponseWriter, r *http.Request, path string) {
	if path == "/api/temp/create" {
		if r.Method != http.MethodPost {
			writeErr(w, http.StatusMethodNotAllowed, "method")
			return
		}
		s.handleTempCreate(w, r)
		return
	}
	if strings.HasPrefix(path, "/api/temp/code/") && strings.HasSuffix(path, "/join") {
		if r.Method != http.MethodPost {
			writeErr(w, http.StatusMethodNotAllowed, "method")
			return
		}
		s.handleTempCodeJoin(w, r, strings.TrimSuffix(strings.TrimPrefix(path, "/api/temp/code/"), "/join"))
		return
	}
	rest := strings.Split(strings.TrimPrefix(path, "/api/temp/"), "/")
	if len(rest) < 2 || rest[0] == "" {
		writeErr(w, http.StatusNotFound, "not_found")
		return
	}
	switch {
	case len(rest) == 2 && rest[1] == "join" && r.Method == http.MethodPost:
		s.handleTempLinkJoin(w, r, rest[0])
	case len(rest) == 2 && rest[1] == "events" && r.Method == http.MethodGet:
		s.handleTempEvents(w, r, rest[0])
	case len(rest) == 2 && rest[1] == "leave" && r.Method == http.MethodPost:
		s.handleTempLeave(w, r, rest[0])
	case len(rest) == 2 && rest[1] == "close" && r.Method == http.MethodPost:
		s.handleTempClose(w, r, rest[0])
	case len(rest) == 2 && rest[1] == "key-grant" && r.Method == http.MethodPost:
		s.handleTempGrant(w, r, rest[0])
	case len(rest) == 2 && rest[1] == "clip" && r.Method == http.MethodPost:
		s.handleTempClip(w, r, rest[0])
	default:
		writeErr(w, http.StatusNotFound, "not_found")
	}
}

func (s *server) readTempBody(w http.ResponseWriter, r *http.Request, max int64) ([]byte, bool) {
	return s.readBody(&req{w: w, r: r}, max)
}

func (s *server) tempResponse(sess *tempSession, member *tempMember) map[string]any {
	return map[string]any{"session_id": sess.id, "code": formatTempCode(sess.code), "member_id": member.id,
		"token": member.token, "expires_at": sess.expiresAt.Unix(),
		"ttl_seconds": int(sess.expiresAt.Sub(sess.createdAt).Seconds())}
}

func (s *server) handleTempCreate(w http.ResponseWriter, r *http.Request) {
	ip := ipKey(s.clientIP(r))
	s.mu.Lock()
	if !s.tempRateLimitLocked(s.ipTempCreates, ip, 10, time.Hour) {
		s.mu.Unlock()
		writeQuota(w, "temp_create_per_ip_hour", int(time.Hour/time.Second))
		return
	}
	s.mu.Unlock()
	body, ok := s.readTempBody(w, r, s.cfg.Guard.MaxBody)
	if !ok {
		return
	}
	var b tempCreateBody
	q := &req{w: w, body: body}
	if !strictBody(q, &b) {
		return
	}
	if !validTempName(b.HostName) || !validTempPlatform(b.HostPlatform) || !validTempPublicKey(b.HostPub) {
		writeErr(w, http.StatusBadRequest, "bad_request")
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	var code string
	for {
		code = randomTempCode()
		if s.tempCodes[code] == nil {
			break
		}
	}
	now := s.now()
	sess := &tempSession{id: v3proto.Hex(randomBytes(16)), code: code, hostName: b.HostName,
		hostPub: b.HostPub, createdAt: now, expiresAt: now.Add(clampTempTTL(b.TTLSeconds)),
		members: map[string]*tempMember{}, pendingGrants: map[string]*tempKeyGrant{},
		recentClips: []tempClipRecord{}, subs: map[*tempSub]struct{}{}}
	host := &tempMember{id: v3proto.Hex(randomBytes(8)), token: randB64u(32), name: b.HostName,
		platform: b.HostPlatform, pub: b.HostPub, isHost: true, joinedAt: now}
	sess.hostID, sess.members[host.id] = host.id, host
	s.tempSessions[sess.id], s.tempCodes[code] = sess, sess
	writeJSON(w, http.StatusOK, s.tempResponse(sess, host))
}

func (s *server) handleTempCodeJoin(w http.ResponseWriter, r *http.Request, rawCode string) {
	ip := ipKey(s.clientIP(r))
	s.mu.Lock()
	if !s.tempRateLimitLocked(s.ipTempJoins, ip, 30, time.Minute) {
		s.mu.Unlock()
		writeQuota(w, "temp_join_per_ip_minute", 60)
		return
	}
	code := normalizeTempCode(rawCode)
	sess := s.tempCodes[code]
	if sess == nil || !s.now().Before(sess.expiresAt) {
		s.mu.Unlock()
		writeErr(w, http.StatusNotFound, "not_found")
		return
	}
	s.mu.Unlock()
	body, ok := s.readTempBody(w, r, s.cfg.Guard.MaxBody)
	if !ok {
		return
	}
	var b tempCodeJoinBody
	q := &req{w: w, body: body}
	if !strictBody(q, &b) {
		return
	}
	if !validTempName(b.Name) || !validTempPlatform(b.Platform) || !validTempPublicKey(b.Pub) {
		writeErr(w, http.StatusBadRequest, "bad_request")
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	sess = s.tempCodes[code]
	if sess == nil || !s.now().Before(sess.expiresAt) {
		writeErr(w, http.StatusNotFound, "not_found")
		return
	}
	if len(sess.members) >= tempMaxMembers {
		writeErr(w, http.StatusTooManyRequests, "room_full")
		return
	}
	member := s.addTempMemberLocked(sess, b.Name, b.Platform, b.Pub, false)
	s.tempBroadcastLocked(sess, "member_joined", map[string]any{"member_id": member.id,
		"name": member.name, "platform": member.platform, "pub": member.pub}, "")
	s.tempBroadcastMembersLocked(sess)
	resp := s.tempResponse(sess, member)
	resp["host_id"], resp["host_name"], resp["host_pub"] = sess.hostID, sess.hostName, sess.hostPub
	resp["members"] = s.tempMembersLocked(sess)
	writeJSON(w, http.StatusOK, resp)
}

func (s *server) handleTempLinkJoin(w http.ResponseWriter, r *http.Request, sessionID string) {
	body, ok := s.readTempBody(w, r, s.cfg.Guard.MaxBody)
	if !ok {
		return
	}
	var b tempLinkJoinBody
	q := &req{w: w, body: body}
	if !strictBody(q, &b) {
		return
	}
	if !validTempName(b.Name) || !validTempPlatform(b.Platform) {
		writeErr(w, http.StatusBadRequest, "bad_request")
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	sess, ok := s.tempSessionLocked(sessionID)
	if !ok {
		writeErr(w, http.StatusNotFound, "not_found")
		return
	}
	if len(sess.members) >= tempMaxMembers {
		writeErr(w, http.StatusTooManyRequests, "room_full")
		return
	}
	member := s.addTempMemberLocked(sess, b.Name, b.Platform, "", false)
	s.tempBroadcastMembersLocked(sess)
	resp := s.tempResponse(sess, member)
	resp["host_id"], resp["host_name"] = sess.hostID, sess.hostName
	resp["members"] = s.tempMembersLocked(sess)
	writeJSON(w, http.StatusOK, resp)
}

func (s *server) addTempMemberLocked(sess *tempSession, name, platform, pub string, host bool) *tempMember {
	m := &tempMember{id: v3proto.Hex(randomBytes(8)), token: randB64u(32), name: name,
		platform: platform, pub: pub, isHost: host, joinedAt: s.now()}
	sess.members[m.id] = m
	return m
}

func (s *server) handleTempGrant(w http.ResponseWriter, r *http.Request, id string) {
	body, ok := s.readTempBody(w, r, s.cfg.Guard.MaxBody)
	if !ok {
		return
	}
	var b tempGrantBody
	q := &req{w: w, body: body}
	if !strictBody(q, &b) {
		return
	}
	if b.TargetMemberID == "" || !validTempB64(b.Nonce, 12, 12) || !validTempB64(b.SealedKey, 1, 4096) {
		writeErr(w, http.StatusBadRequest, "bad_request")
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	sess, ok := s.tempSessionLocked(id)
	if !ok {
		writeErr(w, http.StatusNotFound, "not_found")
		return
	}
	member, ok := s.tempAuthLocked(r, sess)
	if !ok {
		writeErr(w, http.StatusUnauthorized, "unauthorized")
		return
	}
	if !member.isHost || sess.members[b.TargetMemberID] == nil || b.TargetMemberID == sess.hostID {
		writeErr(w, http.StatusForbidden, "forbidden")
		return
	}
	sess.pendingGrants[b.TargetMemberID] = &tempKeyGrant{nonce: b.Nonce, sealedKey: b.SealedKey}
	frame := sseJSON("key_grant", map[string]any{"target_member_id": b.TargetMemberID,
		"nonce": b.Nonce, "sealed_key": b.SealedKey})
	for sub := range sess.subs {
		if sub.memberID == b.TargetMemberID {
			sub.send(frame)
		}
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *server) handleTempClip(w http.ResponseWriter, r *http.Request, id string) {
	body, ok := s.readTempBody(w, r, s.cfg.Guard.MaxBody)
	if !ok {
		return
	}
	var b tempClipBody
	q := &req{w: w, body: body}
	if !strictBody(q, &b) {
		return
	}
	if b.V != 1 || (b.MetaKind != "text" && b.MetaKind != "image") ||
		!validTempB64(b.Nonce, 12, 12) || !validTempB64(b.Ciphertext, 1, int(s.cfg.Limits.MaxImageBytes+tempClipOverhead)) {
		writeErr(w, http.StatusBadRequest, "bad_request")
		return
	}
	decoded, err := v3proto.DecodeB64u(b.Ciphertext, -1)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "bad_request")
		return
	}
	limit := s.cfg.Limits.MaxTextBytes
	limitName := "max_text_bytes"
	if b.MetaKind == "image" {
		limit = s.cfg.Limits.MaxImageBytes
		limitName = "max_image_bytes"
	}
	if int64(len(decoded)) > limit+tempClipOverhead {
		writeQuota(w, limitName, 0)
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	sess, ok := s.tempSessionLocked(id)
	if !ok {
		writeErr(w, http.StatusNotFound, "not_found")
		return
	}
	member, ok := s.tempAuthLocked(r, sess)
	if !ok {
		writeErr(w, http.StatusUnauthorized, "unauthorized")
		return
	}
	record := tempClipRecord{id: v3proto.Hex(randomBytes(8)), senderID: member.id,
		senderName: member.name, senderPlatform: member.platform, metaKind: b.MetaKind,
		nonce: b.Nonce, ciphertext: b.Ciphertext, createdAt: s.now()}
	if len(sess.recentClips) == tempMaxClips {
		zeroTempClip(&sess.recentClips[0])
		sess.recentClips = sess.recentClips[1:]
	}
	sess.recentClips = append(sess.recentClips, record)
	s.tempBroadcastLocked(sess, "clip", map[string]any{"id": record.id, "sender_id": record.senderID,
		"sender_name": record.senderName, "sender_platform": record.senderPlatform, "meta_kind": record.metaKind,
		"nonce": record.nonce, "ciphertext": record.ciphertext, "created_at": record.createdAt.Unix()}, member.id)
	delivered := 0
	for sub := range sess.subs {
		if sub.memberID != member.id {
			delivered++
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"id": record.id, "delivered": delivered})
}

func (s *server) handleTempEvents(w http.ResponseWriter, r *http.Request, id string) {
	fl, ok := w.(http.Flusher)
	if !ok {
		writeErr(w, http.StatusInternalServerError, "internal")
		return
	}
	s.mu.Lock()
	sess, ok := s.tempSessionLocked(id)
	if !ok {
		s.mu.Unlock()
		writeErr(w, http.StatusNotFound, "not_found")
		return
	}
	member, ok := s.tempAuthLocked(r, sess)
	if !ok {
		s.mu.Unlock()
		writeErr(w, http.StatusUnauthorized, "unauthorized")
		return
	}
	sub := newTempSub(member.id)
	for old := range sess.subs {
		if old.memberID == member.id {
			old.terminate()
			delete(sess.subs, old)
		}
	}
	sess.subs[sub] = struct{}{}
	pending := sess.pendingGrants[member.id]
	pendingJoiners := []tempMemberView{}
	if member.isHost {
		for _, m := range sess.members {
			if !m.isHost && m.pub != "" && sess.pendingGrants[m.id] == nil {
				pendingJoiners = append(pendingJoiners, tempMemberView{MemberID: m.id, Name: m.name,
					Platform: m.platform, Pub: m.pub, JoinedAt: m.joinedAt.Unix()})
			}
		}
	}
	ready := map[string]any{"session_id": sess.id, "code": formatTempCode(sess.code),
		"expires_at": sess.expiresAt.Unix(), "host_id": sess.hostID,
		"members": s.tempMembersLocked(sess), "pending_joiners": pendingJoiners}
	if pending != nil {
		ready["pending_key_grant"] = map[string]any{"target_member_id": member.id,
			"nonce": pending.nonce, "sealed_key": pending.sealedKey}
	}
	sub.send(sseJSON("ready", ready))
	s.tempBroadcastMembersLocked(sess)
	s.mu.Unlock()

	h := w.Header()
	h.Set("Content-Type", "text/event-stream")
	h.Set("Cache-Control", "no-store")
	h.Set("X-Accel-Buffering", "no")
	w.WriteHeader(http.StatusOK)
	fl.Flush()
	ping := time.NewTicker(s.cfg.Guard.PingInterval)
	defer ping.Stop()
	rc := http.NewResponseController(w)
	write := func(frame []byte) bool {
		_ = rc.SetWriteDeadline(time.Now().Add(30 * time.Second))
		if _, err := w.Write(frame); err != nil {
			return false
		}
		fl.Flush()
		return true
	}
	for {
		select {
		case frame := <-sub.ch:
			if !write(frame) {
				sub.terminate()
				goto done
			}
		case <-ping.C:
			if !write([]byte(": ping\n\n")) {
				sub.terminate()
				goto done
			}
		case <-sub.done:
			goto done
		case <-r.Context().Done():
			sub.terminate()
			goto done
		}
	}
done:
	s.mu.Lock()
	if current := s.tempSessions[id]; current == sess {
		if _, exists := sess.subs[sub]; exists {
			delete(sess.subs, sub)
			s.tempBroadcastMembersLocked(sess)
		}
	}
	s.mu.Unlock()
}

func (s *server) handleTempLeave(w http.ResponseWriter, r *http.Request, id string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	sess, ok := s.tempSessionLocked(id)
	if !ok {
		writeErr(w, http.StatusNotFound, "not_found")
		return
	}
	member, ok := s.tempAuthLocked(r, sess)
	if !ok {
		writeErr(w, http.StatusUnauthorized, "unauthorized")
		return
	}
	if member.isHost {
		s.closeTempLocked(sess, "host_closed")
		writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
		return
	}
	delete(sess.members, member.id)
	for sub := range sess.subs {
		if sub.memberID == member.id {
			sub.terminate()
			delete(sess.subs, sub)
		}
	}
	delete(sess.pendingGrants, member.id)
	s.tempBroadcastMembersLocked(sess)
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *server) handleTempClose(w http.ResponseWriter, r *http.Request, id string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	sess, ok := s.tempSessionLocked(id)
	if !ok {
		writeErr(w, http.StatusNotFound, "not_found")
		return
	}
	member, ok := s.tempAuthLocked(r, sess)
	if !ok {
		writeErr(w, http.StatusUnauthorized, "unauthorized")
		return
	}
	if !member.isHost {
		writeErr(w, http.StatusForbidden, "forbidden")
		return
	}
	s.closeTempLocked(sess, "host_closed")
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *server) closeTempLocked(sess *tempSession, reason string) {
	s.tempBroadcastLocked(sess, "closed", map[string]string{"reason": reason}, "")
	for sub := range sess.subs {
		sub.terminate()
		delete(sess.subs, sub)
	}
	for _, member := range sess.members {
		member.token = ""
		member.pub = ""
	}
	for id := range sess.pendingGrants {
		delete(sess.pendingGrants, id)
	}
	for i := range sess.recentClips {
		zeroTempClip(&sess.recentClips[i])
	}
	sess.recentClips = nil
	delete(s.tempSessions, sess.id)
	delete(s.tempCodes, sess.code)
}

func zeroTempClip(c *tempClipRecord) {
	c.nonce = ""
	c.ciphertext = ""
	c.senderName = ""
	c.senderPlatform = ""
}

func (s *server) gcTempLocked(now time.Time) {
	for _, sess := range s.tempSessions {
		if !now.Before(sess.expiresAt) {
			s.closeTempLocked(sess, "expired")
		}
	}
}

func randomBytes(n int) []byte {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return b
}
