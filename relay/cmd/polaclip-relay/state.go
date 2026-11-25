package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"sort"
	"time"

	"polaclip-relay/internal/v3proto"
)

// ---------------------------------------------------------------- model

type mboxItem struct {
	msg      v3proto.MailboxMsg
	storedAt time.Time
}

type device struct {
	id         string
	role       string // owner | member
	authKey    []byte // relay_auth_key
	createdAt  string // as supplied by the owner at enroll / init
	enrolledAt time.Time
	knownEpoch uint32 // last epoch this device is known to hold (enroll / mailbox fetch / ack)
	rekey      *mboxItem
	roster     *mboxItem
}

// room holds the persisted registry (top block) and volatile runtime state.
type room struct {
	id         string
	ownerID    string
	ownerAuth  []byte // owner_auth_relay
	epoch      uint32
	rosterRev  uint64
	devices    map[string]*device
	revoked    map[string]string // device_id -> revoked_at (permanent, §10.2)
	createdAt  time.Time
	lastActive time.Time
	everSecond bool

	// volatile: never persisted
	subs      map[string]*sub // by device_id, one stream per device
	history   []*clipItem     // oldest first; current epoch, shared, non-ephemeral only
	histBytes int64
	nextN     int64
	quota     roomQuota
	slot      *pairSlot
}

func newRoom(id string, now time.Time) *room {
	return &room{id: id, devices: map[string]*device{}, revoked: map[string]string{}, subs: map[string]*sub{},
		createdAt: now, lastActive: now}
}

// activeDevices counts non-revoked devices.
func (rm *room) activeDevices() int { return len(rm.devices) }

// ---------------------------------------------------------------- persistence (§10.2, D2)

type stateFile struct {
	Version int        `json:"version"`
	Saved   time.Time  `json:"saved_at"`
	Rooms   []roomJSON `json:"rooms"`
}

type roomJSON struct {
	RoomID             string        `json:"room_id"`
	OwnerDeviceID      string        `json:"owner_device_id"`
	OwnerAuth          string        `json:"owner_auth"`
	CurrentEpoch       uint32        `json:"current_epoch"`
	RosterRev          uint64        `json:"roster_rev"`
	Devices            []deviceJSON  `json:"devices"`
	Revoked            []revokedJSON `json:"revoked"`
	Mailbox            []mboxJSON    `json:"mailbox"`
	CreatedAt          time.Time     `json:"created_at"`
	LastActive         time.Time     `json:"last_active"`
	EverEnrolledSecond bool          `json:"ever_enrolled_second"`
}

type deviceJSON struct {
	DeviceID     string    `json:"device_id"`
	Role         string    `json:"role"`
	RelayAuthKey string    `json:"relay_auth_key"`
	CreatedAt    string    `json:"created_at"`
	RevokedAt    *string   `json:"revoked_at"`
	EnrolledAt   time.Time `json:"enrolled_at"`
	KnownEpoch   uint32    `json:"known_epoch"`
}

type revokedJSON struct {
	DeviceID  string `json:"device_id"`
	RevokedAt string `json:"revoked_at"`
}

type mboxJSON struct {
	DeviceID string             `json:"device_id"`
	StoredAt time.Time          `json:"stored_at"`
	Message  v3proto.MailboxMsg `json:"message"`
}

func (s *server) snapshotLocked() stateFile {
	st := stateFile{Version: 3, Saved: s.now().UTC(), Rooms: []roomJSON{}}
	ids := make([]string, 0, len(s.rooms))
	for id := range s.rooms {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	for _, id := range ids {
		rm := s.rooms[id]
		rj := roomJSON{RoomID: rm.id, OwnerDeviceID: rm.ownerID, OwnerAuth: v3proto.B64u(rm.ownerAuth),
			CurrentEpoch: rm.epoch, RosterRev: rm.rosterRev, CreatedAt: rm.createdAt.UTC(), LastActive: rm.lastActive.UTC(),
			EverEnrolledSecond: rm.everSecond, Devices: []deviceJSON{}, Revoked: []revokedJSON{}, Mailbox: []mboxJSON{}}
		dids := make([]string, 0, len(rm.devices))
		for did := range rm.devices {
			dids = append(dids, did)
		}
		sort.Strings(dids)
		for _, did := range dids {
			d := rm.devices[did]
			rj.Devices = append(rj.Devices, deviceJSON{DeviceID: d.id, Role: d.role, RelayAuthKey: v3proto.B64u(d.authKey),
				CreatedAt: d.createdAt, EnrolledAt: d.enrolledAt.UTC(), KnownEpoch: d.knownEpoch})
			for _, it := range []*mboxItem{d.rekey, d.roster} {
				if it != nil {
					rj.Mailbox = append(rj.Mailbox, mboxJSON{DeviceID: d.id, StoredAt: it.storedAt.UTC(), Message: it.msg})
				}
			}
		}
		rids := make([]string, 0, len(rm.revoked))
		for rid := range rm.revoked {
			rids = append(rids, rid)
		}
		sort.Strings(rids)
		for _, rid := range rids {
			rj.Revoked = append(rj.Revoked, revokedJSON{rid, rm.revoked[rid]})
		}
		st.Rooms = append(st.Rooms, rj)
	}
	return st
}

// persistLocked atomically writes the registry (temp file 0600 + fsync +
// rename + dir fsync). It MUST be called with s.mu held, before responding.
func (s *server) persistLocked() error {
	if s.cfg.StateFile == "" {
		s.dirty = false
		return nil
	}
	b, err := json.MarshalIndent(s.snapshotLocked(), "", " ")
	if err != nil {
		return err
	}
	dir := filepath.Dir(s.cfg.StateFile)
	f, err := os.CreateTemp(dir, ".polaclip-relay-state-*")
	if err != nil {
		return err
	}
	tmp := f.Name()
	fail := func(e error) error { f.Close(); os.Remove(tmp); return e }
	if err := f.Chmod(0o600); err != nil {
		return fail(err)
	}
	if _, err := f.Write(b); err != nil {
		return fail(err)
	}
	if err := f.Sync(); err != nil {
		return fail(err)
	}
	if err := f.Close(); err != nil {
		os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, s.cfg.StateFile); err != nil {
		os.Remove(tmp)
		return err
	}
	if d, err := os.Open(dir); err == nil {
		_ = d.Sync()
		d.Close()
	}
	s.dirty = false
	return nil
}

// loadState restores the registry. Clip history always starts empty.
func (s *server) loadState() error {
	if s.cfg.StateFile == "" {
		return nil
	}
	b, err := os.ReadFile(s.cfg.StateFile)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if st, err := os.Stat(s.cfg.StateFile); err == nil && st.Mode().Perm()&0o077 != 0 {
		log.Printf("state file had mode %#o; tightening to 0600", st.Mode().Perm())
		if err := os.Chmod(s.cfg.StateFile, 0o600); err != nil {
			return err
		}
	}
	var st stateFile
	if err := json.Unmarshal(b, &st); err != nil {
		return fmt.Errorf("parse %s: %v", s.cfg.StateFile, err)
	}
	if st.Version != 3 {
		return fmt.Errorf("%s: unsupported state version %d (v3 relays start from a clean slate)", s.cfg.StateFile, st.Version)
	}
	for _, rj := range st.Rooms {
		if !v3proto.IsHex32(rj.RoomID) || !v3proto.IsHex32(rj.OwnerDeviceID) {
			return fmt.Errorf("state: bad room %q", rj.RoomID)
		}
		oa, err := v3proto.DecodeB64u(rj.OwnerAuth, 32)
		if err != nil {
			return fmt.Errorf("state: room %s owner_auth", rj.RoomID[:8])
		}
		rm := newRoom(rj.RoomID, rj.CreatedAt)
		rm.ownerID, rm.ownerAuth, rm.epoch, rm.rosterRev = rj.OwnerDeviceID, oa, rj.CurrentEpoch, rj.RosterRev
		rm.lastActive, rm.everSecond = rj.LastActive, rj.EverEnrolledSecond
		for _, r := range rj.Revoked {
			rm.revoked[r.DeviceID] = r.RevokedAt
		}
		for _, dj := range rj.Devices {
			k, err := v3proto.DecodeB64u(dj.RelayAuthKey, 32)
			if err != nil || !v3proto.IsHex32(dj.DeviceID) {
				return fmt.Errorf("state: room %s device", rj.RoomID[:8])
			}
			if _, gone := rm.revoked[dj.DeviceID]; gone {
				continue // revocation always wins
			}
			rm.devices[dj.DeviceID] = &device{id: dj.DeviceID, role: dj.Role, authKey: k, createdAt: dj.CreatedAt,
				enrolledAt: dj.EnrolledAt, knownEpoch: dj.KnownEpoch}
		}
		for _, mj := range rj.Mailbox {
			d := rm.devices[mj.DeviceID]
			if d == nil {
				continue
			}
			it := &mboxItem{msg: mj.Message, storedAt: mj.StoredAt}
			if mj.Message.Kind == "rekey" {
				d.rekey = it
			} else {
				d.roster = it
			}
		}
		if rm.devices[rm.ownerID] == nil {
			return fmt.Errorf("state: room %s lost its owner", rj.RoomID[:8])
		}
		s.rooms[rm.id] = rm
	}
	log.Printf("state: restored %d rooms from %s", len(s.rooms), s.cfg.StateFile)
	return nil
}
