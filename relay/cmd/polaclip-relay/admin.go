package main

import (
	"log"
	"net"
	"net/http"
	"net/netip"
	"strings"
	"time"

	"polaclip-relay/internal/v3proto"
)

// isLoopbackDirect implements §10.5.3: the TCP peer must be 127.0.0.1 / ::1
// and the request must carry no forwarding header (a same-host reverse proxy
// would also appear as loopback).
func isLoopbackDirect(r *http.Request) bool {
	for k := range r.Header {
		lk := strings.ToLower(k)
		if lk == "forwarded" || lk == "x-real-ip" || strings.HasPrefix(lk, "x-forwarded-") {
			return false
		}
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return false
	}
	ip, err := netip.ParseAddr(host)
	return err == nil && ip.Unmap().IsLoopback()
}

// handleAdmin serves DELETE /admin/rooms/{id} and POST /admin/rooms/{id}/close.
func (s *server) handleAdmin(w http.ResponseWriter, r *http.Request, path, rawQuery string) {
	if s.cfg.AdminToken == nil || !isLoopbackDirect(r) {
		writeErr(w, 404, "not_found") // route not mounted / not exposed
		return
	}
	parts := strings.Split(strings.TrimPrefix(path, "/admin/rooms/"), "/")
	if !strings.HasPrefix(path, "/admin/rooms/") || !v3proto.IsHex32(parts[0]) {
		writeErr(w, 404, "not_found")
		return
	}
	switch {
	case len(parts) == 1 && r.Method == http.MethodDelete:
	case len(parts) == 2 && parts[1] == "close" && r.Method == http.MethodPost:
	default:
		writeErr(w, 404, "not_found")
		return
	}
	roomID := parts[0]
	q := &req{w: w, r: r, path: path, rawQuery: rawQuery}
	h, err := v3proto.ParseAuthHeaders(r.Header, false)
	if err != nil || h.AdminSig == nil {
		writeErr(w, 403, "admin_required")
		return
	}
	if !v3proto.SkewOK(h.Ts, s.now()) {
		s.staleTs(q)
		return
	}
	ok, _ := s.nonces.Reserve("admin", h.Nonce, s.now())
	if !ok {
		writeErr(w, 403, "admin_required")
		return
	}
	body, ok := s.readBody(q, maxSmallBody)
	if !ok {
		s.nonces.Release("admin", h.Nonce)
		return
	}
	canon := v3proto.Canonical(v3proto.LabelAdmin, r.Method, path, rawQuery, "", h.Ts, h.Nonce, body)
	if !v3proto.Equal(v3proto.HMAC(s.cfg.AdminToken, canon), h.AdminSig) {
		s.nonces.Release("admin", h.Nonce)
		writeErr(w, 403, "admin_required")
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	rm := s.rooms[roomID]
	if rm == nil {
		writeErr(w, 404, "no_room")
		return
	}
	s.dropRoomLocked(rm)
	if err := s.persistLocked(); err != nil {
		log.Printf("persist: %v", err)
		writeErr(w, 500, "persist")
		return
	}
	log.Printf("admin: room %s… closed at %s", roomID[:8], s.now().UTC().Format(time.RFC3339))
	writeJSON(w, 200, map[string]any{"closed": true, "room_id": roomID})
}

// dropRoomLocked disconnects every stream with `revoked {"reason":"closed"}`
// and deletes the room's registry, revocation list, mailbox and history.
func (s *server) dropRoomLocked(rm *room) {
	rm.closeRoomSubsLocked()
	if rm.slot != nil {
		rm.slot.close()
		rm.slot = nil
	}
	s.clearHistoryLocked(rm)
	delete(s.rooms, rm.id)
}
