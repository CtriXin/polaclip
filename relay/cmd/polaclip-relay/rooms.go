package main

import (
	"log"
	"time"

	"polaclip-relay/internal/v3proto"
)

const maxSmallBody = 8 << 10 // init / enroll / slot / respond-free bodies

func (s *server) maxMailboxBody() int64 {
	maxDev := s.cfg.Limits.MaxDevicesPerRoom
	if maxDev < 1 {
		maxDev = 1
	}
	limit := int64(4<<10) + maxDev*int64(24<<10)
	if s.cfg.Guard.MaxBody > 0 && limit > s.cfg.Guard.MaxBody {
		limit = s.cfg.Guard.MaxBody
	}
	return limit
}

func (s *server) persistOr500(q *req) bool {
	if err := s.persistLocked(); err != nil {
		log.Printf("persist: %v", err)
		writeErr(q.w, 500, "persist")
		return false
	}
	return true
}

// ---------------------------------------------------------------- POST /room/init (§10.1)

type initBody struct {
	OwnerAuth string `json:"owner_auth"`
	Device    struct {
		DeviceID     string `json:"device_id"`
		RelayAuthKey string `json:"relay_auth_key"`
	} `json:"device"`
	Epoch uint32 `json:"epoch"`
}

func (s *server) handleRoomInit(q *req) {
	h, err := v3proto.ParseAuthHeaders(q.r.Header, true)
	if err != nil {
		writeErr(q.w, 401, "auth")
		return
	}
	q.hdr = h
	if !v3proto.SkewOK(h.Ts, s.now()) {
		s.staleTs(q)
		return
	}
	if s.cfg.Rooms == "token" && h.AdminSig == nil {
		writeErr(q.w, 403, "admin_required")
		return
	}
	scope := q.roomID + ":" + h.Device
	ok, full := s.nonces.Reserve(scope, h.Nonce, s.now())
	if full || !ok {
		writeErr(q.w, 401, "auth")
		return
	}
	release := func() { s.nonces.Release(scope, h.Nonce) }
	body, ok := s.readBody(q, maxSmallBody)
	if !ok {
		release()
		return
	}
	q.body = body
	var b initBody
	if !strictBody(q, &b) {
		release()
		return
	}
	oa, err1 := v3proto.DecodeB64u(b.OwnerAuth, 32)
	ak, err2 := v3proto.DecodeB64u(b.Device.RelayAuthKey, 32)
	if err1 != nil || err2 != nil || !v3proto.IsHex32(b.Device.DeviceID) || b.Epoch != 1 ||
		!hasFields(body, "owner_auth", "device", "epoch") {
		release()
		writeErr(q.w, 400, "bad_request")
		return
	}
	if b.Device.DeviceID != h.Device {
		release()
		writeErr(q.w, 401, "auth")
		return
	}
	canon := v3proto.Canonical(v3proto.LabelReq, "POST", q.path, q.rawQuery, h.Device, h.Ts, h.Nonce, body)
	if !v3proto.Equal(v3proto.HMAC(ak, canon), h.Sig) { // proves possession of relay_auth_key
		release()
		writeErr(q.w, 401, "auth")
		return
	}
	if s.cfg.Rooms == "token" {
		ac := v3proto.Canonical(v3proto.LabelAdmin, "POST", q.path, q.rawQuery, h.Device, h.Ts, h.Nonce, body)
		if !v3proto.Equal(v3proto.HMAC(s.cfg.AdminToken, ac), h.AdminSig) {
			release()
			writeErr(q.w, 403, "admin_required")
			return
		}
	}
	now := s.now()
	s.mu.Lock()
	defer s.mu.Unlock()
	// rooms_per_ip_hour counts every signature-verified init, including 409s.
	if lim := s.cfg.Limits.RoomsPerIPHour; lim > 0 {
		k := ipKey(s.clientIP(q.r))
		ts := pruneWindow(s.ipRooms[k], now, time.Hour)
		if int64(len(ts)) >= lim {
			s.ipRooms[k] = ts
			writeQuota(q.w, "rooms_per_ip_hour", retryAfter(ts[0], now, time.Hour))
			return
		}
		s.ipRooms[k] = append(ts, now)
	}
	if s.rooms[q.roomID] != nil {
		writeErr(q.w, 409, "exists")
		return
	}
	if len(s.rooms) >= s.cfg.Guard.MaxRooms {
		if oldest := s.oldestUnpairedRoomLocked(); oldest != nil {
			log.Printf("room %s… evicted oldest unpaired room", oldest.id[:8])
			s.dropRoomLocked(oldest)
		} else {
			q.w.Header().Set("Retry-After", "3600")
			writeErr(q.w, 503, "busy")
			return
		}
	}
	rm := newRoom(q.roomID, now)
	rm.ownerID, rm.ownerAuth, rm.epoch, rm.rosterRev = h.Device, oa, 1, 1
	rm.devices[h.Device] = &device{id: h.Device, role: "owner", authKey: ak, createdAt: now.UTC().Format(time.RFC3339),
		enrolledAt: now, knownEpoch: 1}
	s.rooms[q.roomID] = rm
	if !s.persistOr500(q) {
		delete(s.rooms, q.roomID)
		return
	}
	log.Printf("room %s… created", q.roomID[:8])
	writeJSON(q.w, 201, map[string]any{"room_id": q.roomID, "owner_device_id": h.Device, "epoch": 1, "roster_rev": 1})
}

// oldestUnpairedRoomLocked returns the oldest room that has never enrolled a
// second device. The caller must hold s.mu.
func (s *server) oldestUnpairedRoomLocked() *room {
	var oldest *room
	for _, candidate := range s.rooms {
		if candidate.everSecond || len(candidate.devices) > 1 {
			continue
		}
		if oldest == nil || candidate.createdAt.Before(oldest.createdAt) {
			oldest = candidate
		}
	}
	return oldest
}

// ---------------------------------------------------------------- GET /devices

func (s *server) handleDevices(q *req) {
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
	writeJSON(q.w, 200, rm.deviceList())
}

// ---------------------------------------------------------------- POST /devices/enroll (§6.3)

type enrollBody struct {
	DeviceID     string `json:"device_id"`
	RelayAuthKey string `json:"relay_auth_key"`
	CreatedAt    string `json:"created_at"`
}

func (s *server) handleEnroll(q *req) {
	s.enrollDevice(q, true)
}

// handleMemberEnroll lets any active non-revoked member enroll a newly paired device
// even while the original room owner is offline.
func (s *server) handleMemberEnroll(q *req) {
	s.enrollDevice(q, false)
}

func (s *server) enrollDevice(q *req, ownerOnly bool) {
	if !s.authenticate(q, authOpts{owner: ownerOnly, maxBody: maxSmallBody}) {
		return
	}
	var b enrollBody
	if !strictBody(q, &b) {
		return
	}
	ak, err := v3proto.DecodeB64u(b.RelayAuthKey, 32)
	if err != nil || !v3proto.IsHex32(b.DeviceID) || len(b.CreatedAt) > 64 || !hasFields(q.body, "device_id", "relay_auth_key", "created_at") {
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
	if _, gone := rm.revoked[b.DeviceID]; gone || rm.devices[b.DeviceID] != nil {
		writeErr(q.w, 409, "conflict") // a revoked device_id can never be enrolled again
		return
	}
	if int64(rm.activeDevices()) >= s.cfg.Limits.MaxDevicesPerRoom {
		writeQuota(q.w, "max_devices_per_room", 0)
		return
	}
	now := s.now()
	rm.devices[b.DeviceID] = &device{id: b.DeviceID, role: "member", authKey: ak, createdAt: b.CreatedAt, enrolledAt: now, knownEpoch: rm.epoch}
	prevSecond := rm.everSecond
	rm.everSecond = true
	if !s.persistOr500(q) {
		delete(rm.devices, b.DeviceID)
		rm.everSecond = prevSecond
		return
	}
	rm.broadcastDevicesLocked("")
	writeJSON(q.w, 201, map[string]any{"device_id": b.DeviceID, "role": "member", "epoch": rm.epoch, "invited_by": q.dev})
}

// ---------------------------------------------------------------- rekey batches (§6.4, §6.5)

// checkBatchLocked validates a rekey / roster batch: every message is
// well-formed, of `kind`, for this room, at `epoch`, with one shared
// roster_rev > current, and the recipients are exactly the surviving
// non-revoked devices (the owner may be omitted). Returns the roster_rev.
func checkBatchLocked(rm *room, msgs []v3proto.MailboxMsg, kind string, epoch uint32, exclude string) (uint64, bool) {
	if len(msgs) == 0 {
		return 0, false
	}
	seen := map[string]bool{}
	rev := msgs[0].RosterRev
	for i := range msgs {
		m := &msgs[i]
		if m.Validate() != nil || m.Kind != kind || m.RoomID != rm.id || m.KeyEpoch != epoch || m.RosterRev != rev ||
			seen[m.DeviceID] || m.DeviceID == exclude || rm.devices[m.DeviceID] == nil {
			return 0, false
		}
		seen[m.DeviceID] = true
	}
	if rev <= rm.rosterRev {
		return 0, false
	}
	for id := range rm.devices {
		if id != exclude && id != rm.ownerID && !seen[id] {
			return 0, false
		}
	}
	return rev, true
}

type rotateBody struct {
	DeviceID  string               `json:"device_id"`
	NextEpoch uint32               `json:"next_epoch"`
	Mailbox   []v3proto.MailboxMsg `json:"mailbox"`
}

// applyRotationLocked installs a validated rekey batch and the new epoch.
func (s *server) applyRotationLocked(rm *room, next uint32, rev uint64, msgs []v3proto.MailboxMsg) {
	now := s.now()
	rm.epoch, rm.rosterRev = next, rev
	for i := range msgs {
		d := rm.devices[msgs[i].DeviceID]
		d.rekey = &mboxItem{msg: msgs[i], storedAt: now}
		d.roster = nil // any roster for an older epoch is obsolete
	}
	if o := rm.devices[rm.ownerID]; o != nil {
		o.knownEpoch = next
	}
	s.clearHistoryLocked(rm) // only current-epoch envelopes are ever served
}

func (s *server) notifyMailboxLocked(rm *room, msgs []v3proto.MailboxMsg) {
	for i := range msgs {
		if sb := rm.subs[msgs[i].DeviceID]; sb != nil {
			sb.send(sseJSON("mailbox", map[string]any{"key_epoch": msgs[i].KeyEpoch, "roster_rev": msgs[i].RosterRev}))
		}
	}
}

// ---------------------------------------------------------------- POST /devices/kick (§6.4)

func (s *server) handleKick(q *req) {
	if !s.authenticate(q, authOpts{owner: true, maxBody: s.maxMailboxBody()}) {
		return
	}
	var b rotateBody
	if !strictBody(q, &b) {
		return
	}
	if !v3proto.IsHex32(b.DeviceID) || !hasFields(q.body, "device_id", "next_epoch", "mailbox") {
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
	if b.DeviceID == rm.ownerID {
		writeErr(q.w, 409, "owner_cannot_be_kicked")
		return
	}
	if rm.devices[b.DeviceID] == nil || rm.epoch == ^uint32(0) || b.NextEpoch != rm.epoch+1 {
		writeErr(q.w, 409, "conflict")
		return
	}
	rev, ok := checkBatchLocked(rm, b.Mailbox, "rekey", b.NextEpoch, b.DeviceID)
	if !ok {
		writeErr(q.w, 409, "conflict") // a kick without a complete rekey is always refused (D4)
		return
	}
	now := s.now()
	kicked := rm.devices[b.DeviceID]
	prev := struct {
		epoch uint32
		rev   uint64
	}{rm.epoch, rm.rosterRev}
	delete(rm.devices, b.DeviceID)
	rm.revoked[b.DeviceID] = now.UTC().Format(time.RFC3339)
	snap := snapshotMailboxes(rm)
	s.applyRotationLocked(rm, b.NextEpoch, rev, b.Mailbox)
	if !s.persistOr500(q) {
		// roll back so memory matches disk; the owner retries the kick
		rm.devices[b.DeviceID] = kicked
		delete(rm.revoked, b.DeviceID)
		rm.epoch, rm.rosterRev = prev.epoch, prev.rev
		restoreMailboxes(rm, snap)
		return
	}
	s.notifyMailboxLocked(rm, b.Mailbox)
	rm.revokeSubLocked(b.DeviceID, "kicked")
	rm.broadcastDevicesLocked("")
	log.Printf("room %s…: device kicked, epoch %d", rm.id[:8], rm.epoch)
	writeJSON(q.w, 200, map[string]any{"kicked": 1, "epoch": rm.epoch})
}

type mbSnap struct{ rekey, roster *mboxItem }

func snapshotMailboxes(rm *room) map[string]mbSnap {
	m := map[string]mbSnap{}
	for id, d := range rm.devices {
		m[id] = mbSnap{d.rekey, d.roster}
	}
	return m
}

func restoreMailboxes(rm *room, m map[string]mbSnap) {
	for id, sn := range m {
		if d := rm.devices[id]; d != nil {
			d.rekey, d.roster = sn.rekey, sn.roster
		}
	}
}

// ---------------------------------------------------------------- POST /epoch (§6.6, §10.1)

type epochBody struct {
	NextEpoch uint32               `json:"next_epoch"`
	Mailbox   []v3proto.MailboxMsg `json:"mailbox"`
}

func (s *server) handleEpoch(q *req) {
	if !s.authenticate(q, authOpts{owner: true, maxBody: s.maxMailboxBody()}) {
		return
	}
	var b epochBody
	if !strictBody(q, &b) {
		return
	}
	if !hasFields(q.body, "next_epoch", "mailbox") {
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
	if rm.epoch == ^uint32(0) || b.NextEpoch != rm.epoch+1 {
		writeErr(q.w, 409, "conflict")
		return
	}
	rev, ok := checkBatchLocked(rm, b.Mailbox, "rekey", b.NextEpoch, "")
	if !ok {
		writeErr(q.w, 409, "conflict")
		return
	}
	prevE, prevR := rm.epoch, rm.rosterRev
	snap := snapshotMailboxes(rm)
	s.applyRotationLocked(rm, b.NextEpoch, rev, b.Mailbox)
	if !s.persistOr500(q) {
		rm.epoch, rm.rosterRev = prevE, prevR
		restoreMailboxes(rm, snap)
		return
	}
	s.notifyMailboxLocked(rm, b.Mailbox)
	rm.broadcastDevicesLocked("")
	writeJSON(q.w, 200, map[string]any{"epoch": rm.epoch, "roster_rev": rm.rosterRev})
}

// ---------------------------------------------------------------- POST /devices/leave (§6.6)

func (s *server) handleLeave(q *req) {
	if !s.authenticate(q, authOpts{maxBody: maxSmallBody}) {
		return
	}
	if len(q.body) > 0 {
		var empty struct{}
		if !strictBody(q, &empty) {
			return
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	rm := s.rooms[q.roomID]
	if rm == nil || rm.devices[q.dev] == nil {
		writeErr(q.w, 403, "revoked")
		return
	}
	if q.dev == rm.ownerID {
		writeErr(q.w, 409, "owner_cannot_leave")
		return
	}
	d := rm.devices[q.dev]
	delete(rm.devices, q.dev)
	rm.revoked[q.dev] = s.now().UTC().Format(time.RFC3339)
	if !s.persistOr500(q) {
		rm.devices[q.dev] = d
		delete(rm.revoked, q.dev)
		return
	}
	rm.revokeSubLocked(q.dev, "left")
	rm.broadcastDevicesLocked(q.dev)
	writeJSON(q.w, 200, map[string]any{"left": true})
}

// ---------------------------------------------------------------- mailbox (§6.5)

func (s *server) handleMailboxGet(q *req) {
	if !s.authenticate(q, authOpts{}) {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	rm := s.rooms[q.roomID]
	d := (*device)(nil)
	if rm != nil {
		d = rm.devices[q.dev]
	}
	if d == nil {
		writeErr(q.w, 403, "revoked")
		return
	}
	msgs := []v3proto.MailboxMsg{}
	if d.rekey != nil {
		msgs = append(msgs, d.rekey.msg)
	}
	if d.roster != nil {
		msgs = append(msgs, d.roster.msg)
	}
	if d.knownEpoch < rm.epoch && (d.rekey == nil || d.rekey.msg.KeyEpoch < rm.epoch) {
		writeErr(q.w, 410, "mailbox_expired")
		return
	}
	if d.rekey != nil && d.rekey.msg.KeyEpoch > d.knownEpoch {
		d.knownEpoch = d.rekey.msg.KeyEpoch // delivered: the device now holds this epoch's key
		s.dirty = true
	}
	writeJSON(q.w, 200, map[string]any{"messages": msgs, "epoch": rm.epoch, "roster_rev": rm.rosterRev})
}

type mailboxPostBody struct {
	Messages []v3proto.MailboxMsg `json:"messages"`
}

func (s *server) handleMailboxPost(q *req) {
	if !s.authenticate(q, authOpts{owner: true, maxBody: s.maxMailboxBody()}) {
		return
	}
	var b mailboxPostBody
	if !strictBody(q, &b) {
		return
	}
	if !hasFields(q.body, "messages") {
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
	rev, ok := checkBatchLocked(rm, b.Messages, "roster", rm.epoch, "")
	if !ok {
		writeErr(q.w, 409, "conflict")
		return
	}
	prevRev := rm.rosterRev
	snap := snapshotMailboxes(rm)
	now := s.now()
	rm.rosterRev = rev
	for i := range b.Messages {
		rm.devices[b.Messages[i].DeviceID].roster = &mboxItem{msg: b.Messages[i], storedAt: now}
	}
	if !s.persistOr500(q) {
		rm.rosterRev = prevRev
		restoreMailboxes(rm, snap)
		return
	}
	s.notifyMailboxLocked(rm, b.Messages)
	writeJSON(q.w, 200, map[string]any{"stored": len(b.Messages), "roster_rev": rev})
}

type ackBody struct {
	KeyEpoch  uint32 `json:"key_epoch"`
	RosterRev uint64 `json:"roster_rev"`
}

// handleMailboxAck is a relay extension: a device confirms it applied up to
// (key_epoch, roster_rev); the relay drops those messages early.
func (s *server) handleMailboxAck(q *req) {
	if !s.authenticate(q, authOpts{maxBody: maxSmallBody}) {
		return
	}
	var b ackBody
	if !strictBody(q, &b) {
		return
	}
	if !hasFields(q.body, "key_epoch", "roster_rev") {
		writeErr(q.w, 400, "bad_request")
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	rm := s.rooms[q.roomID]
	d := (*device)(nil)
	if rm != nil {
		d = rm.devices[q.dev]
	}
	if d == nil {
		writeErr(q.w, 403, "revoked")
		return
	}
	if b.KeyEpoch > rm.epoch || b.RosterRev > rm.rosterRev {
		writeErr(q.w, 409, "conflict")
		return
	}
	if d.rekey != nil && d.rekey.msg.KeyEpoch <= b.KeyEpoch {
		d.rekey = nil
	}
	if d.roster != nil && d.roster.msg.KeyEpoch <= b.KeyEpoch && d.roster.msg.RosterRev <= b.RosterRev {
		d.roster = nil
	}
	if b.KeyEpoch > d.knownEpoch {
		d.knownEpoch = b.KeyEpoch
	}
	if !s.persistOr500(q) {
		return
	}
	writeJSON(q.w, 200, map[string]any{"ok": true})
}
