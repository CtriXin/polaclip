package main

import (
	"context"
	"log"
	"time"
)

// janitor runs gc periodically.
func (s *server) janitor(ctx context.Context, every time.Duration) {
	t := time.NewTicker(every)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			s.gc()
		}
	}
}

// gc applies every time-based rule (§6.5, §10.2, §10.5): unpaired rooms
// after 24 h, idle rooms after 90 days, mailbox entries after 30 days,
// history TTL, pairing slot expiry, rate-limit windows and the nonce cache.
func (s *server) gc() {
	now := s.now()
	g := s.cfg.Guard
	s.nonces.Purge(now)
	s.mu.Lock()
	defer s.mu.Unlock()
	s.gcTempLocked(now)
	changed := false
	for _, rm := range s.rooms {
		switch {
		case !rm.everSecond && now.Sub(rm.createdAt) >= g.UnpairedRoomTTL:
			log.Printf("gc: unpaired room %s… reclaimed", rm.id[:8])
			s.dropRoomLocked(rm)
			changed = true
			continue
		case now.Sub(rm.lastActive) >= g.IdleRoomTTL && len(rm.subs) == 0:
			log.Printf("gc: idle room %s… reclaimed", rm.id[:8])
			s.dropRoomLocked(rm)
			changed = true
			continue
		}
		for _, d := range rm.devices {
			if d.rekey != nil && now.Sub(d.rekey.storedAt) >= g.MailboxTTL {
				d.rekey, changed = nil, true
			}
			if d.roster != nil && now.Sub(d.roster.storedAt) >= g.MailboxTTL {
				d.roster, changed = nil, true
			}
		}
		s.purgeHistoryLocked(rm)
		rm.quota.prune(now)
		if rm.slot != nil && !now.Before(rm.slot.expires) {
			s.dropSlotLocked(rm)
		}
	}
	for code, entry := range s.pairCodes {
		if !now.Before(entry.expires) {
			delete(s.pairCodes, code)
		}
	}
	for k, ts := range s.ipCodes {
		if ts = pruneWindow(ts, now, time.Minute); len(ts) == 0 {
			delete(s.ipCodes, k)
		} else {
			s.ipCodes[k] = ts
		}
	}
	for k, ts := range s.ipRooms {
		if ts = pruneWindow(ts, now, time.Hour); len(ts) == 0 {
			delete(s.ipRooms, k)
		} else {
			s.ipRooms[k] = ts
		}
	}
	for k, ts := range s.ipCommits {
		if ts = pruneWindow(ts, now, time.Minute); len(ts) == 0 {
			delete(s.ipCommits, k)
		} else {
			s.ipCommits[k] = ts
		}
	}
	for k, ts := range s.ipTempCreates {
		if ts = pruneWindow(ts, now, time.Hour); len(ts) == 0 {
			delete(s.ipTempCreates, k)
		} else {
			s.ipTempCreates[k] = ts
		}
	}
	for k, ts := range s.ipTempJoins {
		if ts = pruneWindow(ts, now, time.Minute); len(ts) == 0 {
			delete(s.ipTempJoins, k)
		} else {
			s.ipTempJoins[k] = ts
		}
	}
	if changed || s.dirty {
		if err := s.persistLocked(); err != nil {
			log.Printf("gc persist: %v", err)
		}
	}
}
