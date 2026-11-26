package pinsync

import "strings"

// PeerKTable binds peer key epochs to the current active roster.
type PeerKTable struct {
	peers map[string]uint32
	epoch uint32
}

func (t *PeerKTable) ensure() {
	if t.peers == nil {
		t.peers = map[string]uint32{}
	}
}
func (t *PeerKTable) Set(peerID string, hasK bool, epoch uint32, activeRoster map[string]bool) {
	t.ensure()
	if !hasK || epoch != t.epoch || !activeRoster[peerID] {
		delete(t.peers, peerID)
		return
	}
	t.peers[peerID] = epoch
}
func (t *PeerKTable) CanSendSecret(peerID string, epoch uint32, activeRoster map[string]bool) bool {
	return t.peers != nil && activeRoster[peerID] && t.peers[peerID] == epoch && t.epoch == epoch
}
func (t *PeerKTable) OnEpochChange(newEpoch uint32) {
	t.epoch = newEpoch
	t.peers = map[string]uint32{}
}
func (t *PeerKTable) OnRosterChange(activeRoster map[string]bool) {
	t.ensure()
	for p := range t.peers {
		if !activeRoster[p] {
			delete(t.peers, p)
		}
	}
}

const MismatchWindowMs int64 = 600000

type mismatchEntry struct {
	peer, typ, id, ch string
	at                int64
}
type MismatchTable struct{ entries map[string]mismatchEntry }

func (t *MismatchTable) Record(peerID, typ, id, advertisedCH string, nowMs int64) {
	if t.entries == nil {
		t.entries = map[string]mismatchEntry{}
	}
	k := peerID + "\x00" + typ + "\x00" + id
	t.entries[k] = mismatchEntry{peerID, typ, id, advertisedCH, nowMs}
}
func (t *MismatchTable) IsSuppressed(peerID, typ, id, advertisedCH string, nowMs int64) bool {
	e, ok := t.entries[peerID+"\x00"+typ+"\x00"+id]
	return ok && e.ch == advertisedCH && nowMs-e.at >= 0 && nowMs-e.at < MismatchWindowMs
}
func (t *MismatchTable) ClearEpoch() { t.entries = map[string]mismatchEntry{} }

const InflightWantTTLMs int64 = 30000

type inflightEntry struct {
	peer string
	at   int64
}
type InflightWantTable struct{ entries map[string]inflightEntry }

func (t *InflightWantTable) Reserve(peerID, typ, id string, nowMs int64) bool {
	if t.entries == nil {
		t.entries = map[string]inflightEntry{}
	}
	k := typ + "\x00" + id
	if e, ok := t.entries[k]; ok && nowMs-e.at < InflightWantTTLMs {
		return e.peer == peerID
	}
	t.entries[k] = inflightEntry{peerID, nowMs}
	return true
}
func (t *InflightWantTable) IsWantedElsewhere(peerID, typ, id string, nowMs int64) bool {
	e, ok := t.entries[typ+"\x00"+id]
	return ok && e.peer != peerID && nowMs-e.at >= 0 && nowMs-e.at < InflightWantTTLMs
}
func (t *InflightWantTable) ClearRecord(typ, id string) { delete(t.entries, typ+"\x00"+id) }
func (t *InflightWantTable) ClearPeer(peerID string) {
	for k, e := range t.entries {
		if e.peer == peerID {
			delete(t.entries, k)
		}
	}
}
func (t *InflightWantTable) ClearAll() { t.entries = map[string]inflightEntry{} }

type limitReject struct {
	digest, typ, id string
	rev             int64
	by, ch          string
}
type LimitRejectTable struct{ entries map[string]limitReject }

func (t *LimitRejectTable) Record(peerID, scopeDigest, typ, id string, rev int64, by, ch string) {
	if t.entries == nil {
		t.entries = map[string]limitReject{}
	}
	t.entries[peerID+"\x00"+typ+"\x00"+id] = limitReject{scopeDigest, typ, id, rev, by, ch}
}
func (t *LimitRejectTable) IsSuppressed(peerID, scopeDigest, typ, id string, rev int64, by, ch string, localLive, maxCap int) bool {
	if localLive < maxCap {
		for k := range t.entries {
			if strings.HasPrefix(k, peerID+"\x00") {
				delete(t.entries, k)
			}
		}
		return false
	}
	e, ok := t.entries[peerID+"\x00"+typ+"\x00"+id]
	return ok && e.digest == scopeDigest && e.typ == typ && e.id == id && e.rev == rev && e.by == by && e.ch == ch
}
func (t *LimitRejectTable) OnPeerDigest(peerID, scopeDigest string) {
	for k, e := range t.entries {
		if strings.HasPrefix(k, peerID+"\x00") && e.digest != scopeDigest {
			delete(t.entries, k)
		}
	}
}
func (t *LimitRejectTable) ClearAll() { t.entries = map[string]limitReject{} }
