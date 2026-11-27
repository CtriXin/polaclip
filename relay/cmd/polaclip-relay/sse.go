package main

import (
	"encoding/json"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"polaclip-relay/internal/v3proto"
)

// sub is one SSE stream. Frames are queued without blocking the producer;
// a subscriber that falls behind the queue limits is disconnected.
type sub struct {
	deviceID    string
	meta        bool
	lanHint     string
	connectedAt time.Time

	ch       chan []byte
	queued   atomic.Int64
	maxBytes int64
	done     chan struct{}
	once     sync.Once
	mu       sync.Mutex
	final    []byte // written just before the stream is closed
}

func newSub(dev string, frames int, maxBytes int64) *sub {
	return &sub{deviceID: dev, ch: make(chan []byte, frames), maxBytes: maxBytes, done: make(chan struct{})}
}

func sseFrame(event string, data []byte) []byte {
	out := make([]byte, 0, len(data)+len(event)+16)
	out = append(out, "event: "...)
	out = append(out, event...)
	out = append(out, "\ndata: "...)
	out = append(out, data...)
	return append(out, "\n\n"...)
}

func sseJSON(event string, v any) []byte {
	b, _ := json.Marshal(v)
	return sseFrame(event, b)
}

// send queues a frame; returns false (and terminates the stream) on overflow.
func (b *sub) send(frame []byte) bool {
	select {
	case <-b.done:
		return false
	default:
	}
	if b.queued.Add(int64(len(frame))) > b.maxBytes {
		b.terminate(nil)
		return false
	}
	select {
	case b.ch <- frame:
		return true
	default:
		b.terminate(nil)
		return false
	}
}

// terminate closes the stream after writing final (if any).
func (b *sub) terminate(final []byte) {
	b.once.Do(func() {
		b.mu.Lock()
		b.final = final
		b.mu.Unlock()
		close(b.done)
	})
}

// ---------------------------------------------------------------- device list

type deviceView struct {
	DeviceID    string `json:"device_id"`
	Role        string `json:"role"` // untrusted UI hint only (§6.5)
	Online      bool   `json:"online"`
	ConnectedAt string `json:"connected_at"`
	LanHint     string `json:"lan_hint"`
}

func (rm *room) deviceList() []deviceView {
	out := make([]deviceView, 0, len(rm.devices))
	ids := make([]string, 0, len(rm.devices))
	for id := range rm.devices {
		ids = append(ids, id)
	}
	sortStrings(ids)
	for _, id := range ids {
		d := rm.devices[id]
		v := deviceView{DeviceID: d.id, Role: d.role}
		if sb := rm.subs[id]; sb != nil {
			v.Online, v.ConnectedAt, v.LanHint = true, sb.connectedAt.UTC().Format(time.RFC3339), sb.lanHint
		}
		out = append(out, v)
	}
	return out
}

// broadcastDevicesLocked pushes `event: devices` to every subscriber.
func (rm *room) broadcastDevicesLocked(left string) {
	payload := map[string]any{"devices": rm.deviceList()}
	if left != "" {
		payload["left"] = left
	}
	f := sseJSON("devices", payload)
	for _, sb := range rm.subs {
		sb.send(f)
	}
}

// revokeSubLocked sends `event: revoked` to a device's stream and closes it.
func (rm *room) revokeSubLocked(dev, reason string) {
	if sb := rm.subs[dev]; sb != nil {
		sb.terminate(sseJSON("revoked", map[string]string{"reason": reason, "device_id": dev}))
		delete(rm.subs, dev)
	}
}

// closeRoomSubsLocked sends `revoked {"reason":"closed"}` to all subscribers.
func (rm *room) closeRoomSubsLocked() {
	f := sseJSON("revoked", map[string]string{"reason": "closed"})
	for id, sb := range rm.subs {
		sb.terminate(f)
		delete(rm.subs, id)
	}
}

func (s *server) closeAll() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.closed = true
	for _, rm := range s.rooms {
		for id, sb := range rm.subs {
			sb.terminate(nil)
			delete(rm.subs, id)
		}
	}
	for _, sess := range s.tempSessions {
		s.closeTempLocked(sess, "closed")
	}
}

// ---------------------------------------------------------------- GET /events (§5.4, §10.4)

func (s *server) handleEvents(q *req) {
	if !s.authenticate(q, authOpts{}) {
		return
	}
	vals, err := url.ParseQuery(q.rawQuery)
	if err != nil {
		writeErr(q.w, 400, "bad_request")
		return
	}
	for k := range vals {
		if k != "meta" && k != "since" {
			writeErr(q.w, 400, "bad_request")
			return
		}
	}
	meta := vals.Get("meta") == "1"
	since := vals.Get("since")
	hint := q.r.Header.Get(v3proto.HdrLanHint)
	if hint != "" && !v3proto.ValidLanHintSyntax(hint) {
		writeErr(q.w, 400, "bad_request")
		return
	}
	fl, ok := q.w.(http.Flusher)
	if !ok {
		writeErr(q.w, 500, "internal")
		return
	}
	g := s.cfg.Guard
	sb := newSub(q.dev, g.SubQueueFrames, g.SubQueueBytes)
	sb.meta, sb.lanHint, sb.connectedAt = meta, hint, s.now()

	s.mu.Lock()
	rm := s.rooms[q.roomID]
	if rm == nil || rm.devices[q.dev] == nil || s.closed {
		s.mu.Unlock()
		writeErr(q.w, 403, "revoked")
		return
	}
	if old := rm.subs[q.dev]; old != nil {
		old.terminate(nil) // a reconnecting device replaces its own stale stream
		delete(rm.subs, q.dev)
	}
	if len(rm.subs) >= g.MaxSubsPerRoom {
		s.mu.Unlock()
		q.w.Header().Set("Retry-After", "30")
		writeErr(q.w, 503, "busy")
		return
	}
	rm.subs[q.dev] = sb
	s.purgeHistoryLocked(rm)
	latest := ""
	if n := len(rm.history); n > 0 {
		latest = rm.history[n-1].id
	}
	sb.send(sseJSON("ready", map[string]any{
		"devices": rm.deviceList(), "latest_id": latest, "epoch": rm.epoch, "roster_rev": rm.rosterRev,
		"server_ts": s.now().Unix(), "instance_id": s.instanceID,
	}))
	for _, c := range s.catchUpLocked(rm, since, q.dev) {
		sb.send(sseFrame("clip", c.wire(meta)))
	}
	rm.broadcastDevicesLocked("")
	s.mu.Unlock()

	h := q.w.Header()
	h.Set("Content-Type", "text/event-stream")
	h.Set("X-Accel-Buffering", "no")
	q.w.WriteHeader(200)
	fl.Flush()
	rc := http.NewResponseController(q.w)

	ping := time.NewTicker(g.PingInterval)
	defer ping.Stop()
	write := func(b []byte) bool {
		_ = rc.SetWriteDeadline(time.Now().Add(30 * time.Second))
		if _, err := q.w.Write(b); err != nil {
			return false
		}
		fl.Flush()
		return true
	}
	defer func() {
		sb.terminate(nil)
		s.mu.Lock()
		if rm := s.rooms[q.roomID]; rm != nil && rm.subs[q.dev] == sb {
			delete(rm.subs, q.dev)
			rm.broadcastDevicesLocked("")
		}
		s.mu.Unlock()
	}()
	for {
		select {
		case f := <-sb.ch:
			sb.queued.Add(-int64(len(f)))
			if !write(f) {
				return
			}
		case <-sb.done:
			// Drain what was queued before termination, then the final frame.
		drain:
			for {
				select {
				case f := <-sb.ch:
					if !write(f) {
						return
					}
				default:
					break drain
				}
			}
			sb.mu.Lock()
			final := sb.final
			sb.mu.Unlock()
			if final != nil {
				write(final)
			}
			return
		case <-ping.C:
			if !write([]byte(": ping\n\n")) {
				return
			}
		case <-q.r.Context().Done():
			return
		}
	}
}

func sortStrings(a []string) {
	// small insertion sort keeps the device list stable without importing sort here
	for i := 1; i < len(a); i++ {
		for j := i; j > 0 && strings.Compare(a[j-1], a[j]) > 0; j-- {
			a[j-1], a[j] = a[j], a[j-1]
		}
	}
}

var _ = strconv.Itoa
