// Package pinsync is the Go reference implementation of PinSync v2
// (PROTOCOL_V3.md §18). It is NOT linked into polaclip-relay: the relay
// forwards PinSync traffic as ordinary opaque v3 envelopes and never sees a
// record. The package exists so that spec/pin-sync-vectors.json is generated
// and verified by code (go test ./internal/pinsync), the same way cmd/v3vec
// backs spec/v3/vectors.json. Go stdlib only.
package pinsync

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"unicode/utf8"
)

// §18.11 constants.
const (
	Version = 2

	MaxItems              = 400   // live items visible on one device across both scopes
	MaxGroups             = 12    // live custom groups (built-ins not counted)
	MaxTombstones         = 500   // per scope, deterministic trim (§18.6 N2)
	MaxItemTextBytes      = 65536 // 64 KiB, UTF-8
	MaxTitleBytes         = 256
	MaxGroupNameBytes     = 64
	MaxSrcBytes           = 128
	MaxMsgBytes           = 180000 // raw_bytes of one PinSync message
	MaxBatchMessages      = 64
	FutureSkewMs          = 600000 // 10 min
	BulkGateWindowMs      = 600000
	MaxRev                = 1<<53 - 1
	VaultMinPassphraseLen = 8
	VaultMaxFileBytes     = 64 << 20

	GroupCommon = "common"
	GroupSecret = "secret"
	// SystemBy is reserved for synthesized tombstones and floor promotion.
	// It sorts below any real writer at the same revision.
	SystemBy = "00000000000000000000000000000000"

	ScopeCommon = "c"
	ScopeSecret = "k"

	GateMinDeletes = 5
	GatePercent    = 25
)

// TextBuckets are the inner-frame sizes a PinSync message is padded to (§18.2).
var TextBuckets = []int{256, 1024, 4096, 16384, 65536, 262144}

var (
	uuidRe  = regexp.MustCompile(`^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)
	byRe    = regexp.MustCompile(`^[0-9a-f]{32}$`)
	colorRe = regexp.MustCompile(`^#[0-9A-F]{6}$`)
)

// Group is a custom pin group record. Field order is the reference wire order.
type Group struct {
	ID    string `json:"id"`
	Rev   int64  `json:"rev"`
	By    string `json:"by"`
	Del   bool   `json:"del"`
	Name  string `json:"name"`
	Color string `json:"color"`
	Ord   int64  `json:"ord"`
}

// Item is a pinned item record. Cat is the creation time (Unix ms), set once
// by the creating device and carried unchanged by every later version.
type Item struct {
	ID     string `json:"id"`
	Rev    int64  `json:"rev"`
	By     string `json:"by"`
	Del    bool   `json:"del"`
	Gid    string `json:"gid"`
	Title  string `json:"title"`
	Text   string `json:"text"`
	Secret bool   `json:"secret"`
	Src    string `json:"src"`
	Cat    int64  `json:"cat"`
	Ord    int64  `json:"ord"`
}

// State is a replica: every record keyed by id. Slices are kept sorted by id.
type State struct {
	Groups []Group `json:"g"`
	Items  []Item  `json:"i"`
	FloorC int64   `json:"fc,omitempty"`
	FloorK int64   `json:"fk,omitempty"`
}

func (s State) Floor(scope string) int64 {
	if scope == ScopeSecret {
		return s.FloorK
	}
	return s.FloorC
}
func (s *State) SetFloor(scope string, v int64) {
	if scope == ScopeSecret {
		s.FloorK = v
	} else {
		s.FloorC = v
	}
}

func textOK(s string, min, max int) bool {
	return utf8.ValidString(s) && len(s) >= min && len(s) <= max
}

func headOK(id string, rev int64, by string) bool {
	return uuidRe.MatchString(id) && rev >= 1 && rev <= MaxRev && byRe.MatchString(by)
}

// Valid applies the §18.3 record rules.
func (g Group) Valid() bool {
	if !headOK(g.ID, g.Rev, g.By) {
		return false
	}
	if g.Del {
		return g.Name == "" && g.Color == "" && g.Ord == 0
	}
	return textOK(g.Name, 1, MaxGroupNameBytes) && colorRe.MatchString(g.Color) && g.Ord >= 0 && g.Ord <= MaxRev
}

// Valid applies the §18.3 record rules.
func (it Item) Valid() bool {
	if !headOK(it.ID, it.Rev, it.By) {
		return false
	}
	if it.Del {
		return it.Gid == "" && it.Title == "" && it.Text == "" && it.Src == "" && it.Cat == 0 && it.Ord == 0
	}
	if it.Gid != GroupCommon && it.Gid != GroupSecret && !uuidRe.MatchString(it.Gid) {
		return false
	}
	if it.Gid == GroupSecret && !it.Secret {
		return false
	}
	return textOK(it.Title, 0, MaxTitleBytes) && textOK(it.Text, 1, MaxItemTextBytes) &&
		textOK(it.Src, 0, MaxSrcBytes) && it.Cat >= 0 && it.Cat <= MaxRev && it.Ord >= 0 && it.Ord <= MaxRev
}

func ns(s string) string            { return strconv.Itoa(len(s)) + ":" + s }
func hashContent(pre string) string { sum := sha256.Sum256([]byte(pre)); return B64u(sum[:]) }
func (g Group) ContentHash() string {
	return hashContent("g\n" + bit(g.Del) + "\n" + ns(g.Name) + "\n" + ns(g.Color) + "\n" + strconv.FormatInt(g.Ord, 10) + "\n")
}
func (it Item) ContentHash() string {
	return hashContent("i\n" + bit(it.Del) + "\n" + bit(it.Secret) + "\n" + ns(it.Gid) + "\n" + ns(it.Title) + "\n" + ns(it.Text) + "\n" + ns(it.Src) + "\n" + strconv.FormatInt(it.Cat, 10) + "\n" + strconv.FormatInt(it.Ord, 10) + "\n")
}
func NewerVersion(revA int64, byA, chA string, revB int64, byB, chB string) bool {
	if revA != revB {
		return revA > revB
	}
	if byA != byB {
		return byA > byB
	}
	return chA > chB
}

// Newer reports whether version (revA, byA) beats (revB, byB): higher rev,
// then bytewise-larger by (§18.5).
func Newer(revA int64, byA string, revB int64, byB string) bool {
	if revA != revB {
		return revA > revB
	}
	return byA > byB
}

// LocalRev is the rev a device assigns to its own write (§18.3).
func LocalRev(nowMs, oldRev int64) int64 {
	if oldRev+1 > nowMs {
		return oldRev + 1
	}
	return nowMs
}

func (s State) sorted() State {
	g := append([]Group{}, s.Groups...)
	i := append([]Item{}, s.Items...)
	sort.Slice(g, func(a, b int) bool { return g[a].ID < g[b].ID })
	sort.Slice(i, func(a, b int) bool { return i[a].ID < i[b].ID })
	return State{Groups: g, Items: i, FloorC: s.FloorC, FloorK: s.FloorK}
}

// ---------------------------------------------------------------- digest

func bit(b bool) string {
	if b {
		return "1"
	}
	return "0"
}

// DigestLines returns the sorted canonical lines of one scope (§18.7), each
// WITHOUT its trailing "\n". Scope "c" = every group + items with
// secret=false; scope "k" = items with secret=true.
func DigestLines(s State, scope string) []string {
	var out []string
	line := func(typ, id string, rev int64, by string, del bool, ch string) {
		out = append(out, typ+"\t"+id+"\t"+strconv.FormatInt(rev, 10)+"\t"+by+"\t"+bit(del)+"\t"+ch)
	}
	if floor := s.Floor(scope); floor > 0 {
		out = append(out, "f\t"+strconv.FormatInt(floor, 10))
	}
	if scope == ScopeCommon {
		for _, g := range s.Groups {
			line("g", g.ID, g.Rev, g.By, g.Del, g.ContentHash())
		}
	}
	for _, it := range s.Items {
		if it.Secret == (scope == ScopeSecret) {
			line("i", it.ID, it.Rev, it.By, it.Del, it.ContentHash())
		}
	}
	sort.Strings(out)
	return out
}

// Canonical is the exact byte string that is hashed: every line + "\n".
func Canonical(lines []string) string {
	var b strings.Builder
	for _, l := range lines {
		b.WriteString(l)
		b.WriteByte('\n')
	}
	return b.String()
}

// B64u is base64url without padding (§2).
func B64u(b []byte) string { return base64.RawURLEncoding.EncodeToString(b) }

// Digest returns (n, h) of one scope.
func Digest(s State, scope string) (int, string) {
	lines := DigestLines(s, scope)
	sum := sha256.Sum256([]byte(Canonical(lines)))
	return len(lines), B64u(sum[:])
}

// ---------------------------------------------------------------- merge

// Drop records why an incoming record was not merged.
type Drop struct {
	Type   string `json:"type"` // "g" | "i" | "f"
	ID     string `json:"id"`
	Reason string `json:"reason"`
}

// Drop reasons (§18.5).
const (
	DropInvalid    = "invalid"
	DropScopeOff   = "scope_disabled"
	DropFuture     = "future_rev"
	DropSecret     = "secret_changed"
	DropStaleFloor = "stale_floor"
	DropLimit      = "limit_exceeded"
)

// ValidFloor checks the range and future-skew limit for an advertised floor.
func ValidFloor(f, nowMs int64) bool {
	return f >= 0 && f <= MaxRev && f <= nowMs+FutureSkewMs
}

// AcceptWireVersion reports whether a PinSync wire version is supported.
func AcceptWireVersion(v int) bool { return v == Version }

// Merge reconciles floors, validates incoming records, applies LWW and ranks
// the resulting live records against the caps. It does not normalize or gate.
func Merge(local, in State, nowMs int64, kEnabled bool) (State, []Drop) {
	return merge(local, in, nowMs, kEnabled)
}

// merge applies incoming records in two passes. Existing local live records are
// never displaced by a cap. Only incoming live IDs that are new (or resurrect
// a local tombstone) compete for remaining capacity.
func merge(local, in State, nowMs int64, kEnabled bool) (State, []Drop) {
	drops := []Drop{}
	limitDrops := []Drop{}
	fc, fk := local.FloorC, local.FloorK
	if in.FloorC > nowMs+FutureSkewMs {
		drops = append(drops, Drop{"f", ScopeCommon, DropFuture})
	} else if !ValidFloor(in.FloorC, nowMs) {
		drops = append(drops, Drop{"f", ScopeCommon, DropInvalid})
	} else if in.FloorC > fc {
		fc = in.FloorC
	}
	if in.FloorK != 0 && !kEnabled {
		drops = append(drops, Drop{"f", ScopeSecret, DropScopeOff})
	} else if in.FloorK > nowMs+FutureSkewMs {
		drops = append(drops, Drop{"f", ScopeSecret, DropFuture})
	} else if !ValidFloor(in.FloorK, nowMs) {
		drops = append(drops, Drop{"f", ScopeSecret, DropInvalid})
	} else if in.FloorK > fk {
		fk = in.FloorK
	}

	gm := map[string]Group{}
	im := map[string]Item{}
	for _, g := range local.Groups {
		gm[g.ID] = g
	}
	for _, it := range local.Items {
		im[it.ID] = it
	}
	validG, validI := map[string]Group{}, map[string]Item{}
	for _, g := range in.Groups {
		switch {
		case !g.Valid():
			drops = append(drops, Drop{"g", g.ID, DropInvalid})
		case g.Rev > nowMs+FutureSkewMs:
			drops = append(drops, Drop{"g", g.ID, DropFuture})
		case g.Rev <= fc:
			drops = append(drops, Drop{"g", g.ID, DropStaleFloor})
		default:
			if old, ok := validG[g.ID]; !ok || NewerVersion(g.Rev, g.By, g.ContentHash(), old.Rev, old.By, old.ContentHash()) {
				validG[g.ID] = g
			}
		}
	}
	for _, it := range in.Items {
		old, known := im[it.ID]
		switch {
		case !it.Valid():
			drops = append(drops, Drop{"i", it.ID, DropInvalid})
		case it.Secret && !kEnabled:
			drops = append(drops, Drop{"i", it.ID, DropScopeOff})
		case it.Rev > nowMs+FutureSkewMs:
			drops = append(drops, Drop{"i", it.ID, DropFuture})
		case known && old.Secret != it.Secret:
			drops = append(drops, Drop{"i", it.ID, DropSecret})
		case it.Rev <= func() int64 {
			if it.Secret {
				return fk
			}
			return fc
		}():
			drops = append(drops, Drop{"i", it.ID, DropStaleFloor})
		default:
			if prior, ok := validI[it.ID]; !ok || NewerVersion(it.Rev, it.By, it.ContentHash(), prior.Rev, prior.By, prior.ContentHash()) {
				validI[it.ID] = it
			}
		}
	}
	// Prune local records at the merged floor, while allowing a valid incoming
	// version above that floor to replace the local record.
	for id, g := range gm {
		if g.Rev <= fc {
			if x, ok := validG[id]; !ok || x.Rev <= fc {
				delete(gm, id)
			}
		}
	}
	for id, it := range im {
		floor := fc
		if it.Secret {
			floor = fk
		}
		if it.Rev <= floor {
			if x, ok := validI[id]; !ok || x.Rev <= floor {
				delete(im, id)
			}
		}
	}

	// Pass 1: tombstones and updates to IDs already present in the replica.
	for id, g := range validG {
		old, ok := gm[id]
		if g.Del || (ok && !old.Del) {
			if !ok || NewerVersion(g.Rev, g.By, g.ContentHash(), old.Rev, old.By, old.ContentHash()) {
				gm[id] = g
			}
		}
	}
	for id, it := range validI {
		old, ok := im[id]
		if it.Del || (ok && !old.Del) {
			if !ok || NewerVersion(it.Rev, it.By, it.ContentHash(), old.Rev, old.By, old.ContentHash()) {
				im[id] = it
			}
		}
	}

	// Pass 2: new live IDs and resurrection of local tombstones compete only
	// for free slots. Incoming candidates use deterministic descending rank.
	gr := []capRank{}
	ir := []capRank{}
	for id, g := range validG {
		if g.Del {
			continue
		}
		old, ok := gm[id]
		if !ok || (old.Del && NewerVersion(g.Rev, g.By, g.ContentHash(), old.Rev, old.By, old.ContentHash())) {
			gr = append(gr, capRank{id, g.Rev, g.By, g.ContentHash()})
		}
	}
	for id, it := range validI {
		if it.Del {
			continue
		}
		old, ok := im[id]
		if !ok || (old.Del && NewerVersion(it.Rev, it.By, it.ContentHash(), old.Rev, old.By, old.ContentHash())) {
			ir = append(ir, capRank{id, it.Rev, it.By, it.ContentHash()})
		}
	}
	rankDesc := func(a, b capRank) bool {
		if a.rev != b.rev {
			return a.rev > b.rev
		}
		if a.by != b.by {
			return a.by > b.by
		}
		if a.ch != b.ch {
			return a.ch > b.ch
		}
		return a.id > b.id
	}
	sort.Slice(gr, func(i, j int) bool { return rankDesc(gr[i], gr[j]) })
	sort.Slice(ir, func(i, j int) bool { return rankDesc(ir[i], ir[j]) })
	liveG := 0
	for _, g := range gm {
		if !g.Del {
			liveG++
		}
	}
	for _, r := range gr {
		if liveG < MaxGroups {
			gm[r.id] = validG[r.id]
			liveG++
		} else {
			limitDrops = append(limitDrops, Drop{"g", r.id, DropLimit})
		}
	}
	liveI := 0
	for _, it := range im {
		if !it.Del {
			liveI++
		}
	}
	for _, r := range ir {
		if liveI < MaxItems {
			im[r.id] = validI[r.id]
			liveI++
		} else {
			limitDrops = append(limitDrops, Drop{"i", r.id, DropLimit})
		}
	}
	sort.Slice(limitDrops, func(i, j int) bool {
		if limitDrops[i].Type != limitDrops[j].Type {
			return limitDrops[i].Type < limitDrops[j].Type
		}
		return limitDrops[i].ID < limitDrops[j].ID
	})
	drops = append(drops, limitDrops...)
	out := State{FloorC: fc, FloorK: fk}
	for _, g := range gm {
		out.Groups = append(out.Groups, g)
	}
	for _, it := range im {
		out.Items = append(out.Items, it)
	}
	return out.sorted(), drops
}

func itemFloor(s State, it Item) int64 {
	if it.Secret {
		return s.FloorK
	}
	return s.FloorC
}

type capRank struct {
	id     string
	rev    int64
	by, ch string
}

func capEvictions(live []capRank, limit int, protected map[string]bool) []string {
	if len(live) <= limit {
		return nil
	}
	sort.Slice(live, func(a, b int) bool {
		x, y := live[a], live[b]
		if protected[x.id] != protected[y.id] {
			return protected[x.id]
		}
		if x.rev == y.rev && x.by == y.by && x.ch == y.ch {
			return x.id > y.id
		}
		return NewerVersion(x.rev, x.by, x.ch, y.rev, y.by, y.ch)
	})
	evicted := make([]string, 0, len(live)-limit)
	for _, r := range live[limit:] {
		evicted = append(evicted, r.id)
	}
	sort.Strings(evicted)
	return evicted
}

// ---------------------------------------------------------------- normalization

// Tombstone clears an item to its tombstone form, keeping id and secret.
func Tombstone(it Item, rev int64, by string) Item {
	return Item{ID: it.ID, Rev: rev, By: by, Del: true, Secret: it.Secret}
}

// Dedup implements §18.6 N1: among live items with identical
// (secret, gid, text) the smallest id survives; every other one becomes a
// tombstone {rev = max(winner.rev, loser.rev) + 1, by = SystemBy}.
// It returns the new state and the synthesized tombstones (sorted by id).
func Dedup(s State) (State, []Item) {
	s = s.sorted()
	type key struct {
		secret    bool
		gid, text string
	}
	winner := map[key]int{}
	synth := []Item{}
	for i := range s.Items {
		it := s.Items[i]
		if it.Del {
			continue
		}
		k := key{it.Secret, it.Gid, it.Text}
		w, seen := winner[k]
		if !seen {
			winner[k] = i // items are sorted by id: first seen = smallest id
			continue
		}
		rev := s.Items[w].Rev
		if it.Rev > rev {
			rev = it.Rev
		}
		t := Tombstone(it, rev+1, SystemBy)
		s.Items[i] = t
		synth = append(synth, t)
	}
	return s, synth
}

type tomb struct {
	typ, id, by string
	rev         int64
}

// TrimTombstones implements §18.6 N2: per scope advance the floor to the
// largest revision outside the cap, remove all covered tombstones and promote
// covered live records.
// It returns the new state and the removed "type\tid" keys, sorted.
func TrimTombstones(s State, max int) (State, []string) {
	s = s.sorted()
	removed := map[string]bool{}
	for _, scope := range []string{ScopeCommon, ScopeSecret} {
		var ts []tomb
		if scope == ScopeCommon {
			for _, g := range s.Groups {
				if g.Del {
					ts = append(ts, tomb{"g", g.ID, g.By, g.Rev})
				}
			}
		}
		for _, it := range s.Items {
			if it.Del && it.Secret == (scope == ScopeSecret) {
				ts = append(ts, tomb{"i", it.ID, it.By, it.Rev})
			}
		}
		floor := s.Floor(scope)
		if len(ts) > max {
			sort.Slice(ts, func(a, b int) bool {
				x, y := ts[a], ts[b]
				if x.rev != y.rev {
					return x.rev > y.rev
				}
				if x.by != y.by {
					return x.by > y.by
				}
				if x.id != y.id {
					return x.id > y.id
				}
				return x.typ > y.typ
			})
			if ts[max].rev > floor {
				floor = ts[max].rev
			}
		}
		if floor > 0 {
			s.SetFloor(scope, floor)
			for _, t := range ts {
				if t.rev <= floor {
					removed[t.typ+"\t"+t.id] = true
				}
			}
			if scope == ScopeCommon {
				for i := range s.Groups {
					if !s.Groups[i].Del && s.Groups[i].Rev <= floor && floor < MaxRev {
						s.Groups[i].Rev = floor + 1
						s.Groups[i].By = SystemBy
					}
				}
				for i := range s.Items {
					if !s.Items[i].Del && !s.Items[i].Secret && s.Items[i].Rev <= floor && floor < MaxRev {
						s.Items[i].Rev = floor + 1
						s.Items[i].By = SystemBy
					}
				}
			} else {
				for i := range s.Items {
					if !s.Items[i].Del && s.Items[i].Secret && s.Items[i].Rev <= floor && floor < MaxRev {
						s.Items[i].Rev = floor + 1
						s.Items[i].By = SystemBy
					}
				}
			}
		}
	}
	out := State{Groups: []Group{}, Items: []Item{}, FloorC: s.FloorC, FloorK: s.FloorK}
	for _, g := range s.Groups {
		if !removed["g\t"+g.ID] {
			out.Groups = append(out.Groups, g)
		}
	}
	for _, it := range s.Items {
		if !removed["i\t"+it.ID] {
			out.Items = append(out.Items, it)
		}
	}
	keys := make([]string, 0, len(removed))
	for k := range removed {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return out.sorted(), keys
}

// Normalize runs N1 then N2.
func Normalize(s State) State {
	s, _ = Dedup(s)
	s, _ = TrimTombstones(s, MaxTombstones)
	return s
}

// EffectiveGid implements §18.6 N3 (a read-time view, never written back):
// a live item whose gid is not a built-in and does not name a live group is
// shown in "common".
func EffectiveGid(s State, it Item) string {
	if it.Gid == GroupCommon || it.Gid == GroupSecret {
		return it.Gid
	}
	for _, g := range s.Groups {
		if g.ID == it.Gid && !g.Del {
			return it.Gid
		}
	}
	return GroupCommon
}

// MoveScope implements §18.4: changing `secret` re-IDs the item. It returns
// the tombstone of the old id (old scope) and the new record (new scope),
// both at rev = LocalRev(now, old.rev) written by self.
func MoveScope(old Item, newID, toGid string, toSecret bool, nowMs int64, self string) (Item, Item) {
	rev := LocalRev(nowMs, old.Rev)
	created := old
	created.ID, created.Rev, created.By, created.Gid, created.Secret = newID, rev, self, toGid, toSecret
	return Tombstone(old, rev, self), created
}

// ---------------------------------------------------------------- bulk-delete gate

// GateTriggered implements §18.9: D > max(5, 25% of L), in integers.
func GateTriggered(live, deletions int) bool {
	return deletions > GateMinDeletes && deletions*100 > live*GatePercent
}

// BatchResult is the outcome of ApplyBatch.
type BatchResult struct {
	State       State
	Drops       []Drop
	Live        int    // local live items before the batch
	Deletions   int    // local live items removed by the merge, before normalization
	Triggered   bool   // the gate held back destructive changes
	Quarantined []Item // held-back explicit and floor-derived tombstones, sorted by ID
}

type DeletionEvent struct {
	AtMs int64
	ID   string
}

// PruneDeletionWindow keeps events within the window and allowed future skew.
func PruneDeletionWindow(window []DeletionEvent, nowMs int64) []DeletionEvent {
	out := make([]DeletionEvent, 0, len(window))
	for _, ev := range window {
		if ev.AtMs >= nowMs-BulkGateWindowMs && ev.AtMs <= nowMs+FutureSkewMs {
			out = append(out, ev)
		}
	}
	return out
}

// ApplyBatch applies the bulk-delete gate to one batch, then normalizes.
func ApplyBatch(local, in State, nowMs int64, kEnabled bool) BatchResult {
	res, _ := ApplyBatchWindowed(local, in, nowMs, kEnabled, nil)
	return res
}

// ApplyBatchWindowed applies the cumulative bulk-delete gate and returns only
// events in the current window, including newly accepted batch deletions.
func ApplyBatchWindowed(local, in State, nowMs int64, kEnabled bool, window []DeletionEvent) (BatchResult, []DeletionEvent) {
	window = PruneDeletionWindow(window, nowMs)
	merged, drops := Merge(local, in, nowMs, kEnabled)
	res := BatchResult{Drops: drops, Quarantined: []Item{}}
	after := make(map[string]Item, len(merged.Items))
	for _, it := range merged.Items {
		after[it.ID] = it
	}

	live, deleted := map[string]bool{}, map[string]bool{}
	rollback := map[string]bool{}
	for _, it := range local.Items {
		if it.Del {
			continue
		}
		live[it.ID] = true
		next, present := after[it.ID]
		if present && !next.Del {
			continue
		}
		deleted[it.ID] = true
		floor := itemFloor(merged, it)
		covered := floor > itemFloor(local, it) && it.Rev <= floor
		if covered {
			scope := ScopeCommon
			if it.Secret {
				scope = ScopeSecret
			}
			rollback[scope] = true
		}
		switch {
		case present:
			res.Quarantined = append(res.Quarantined, next)
		case covered:
			res.Quarantined = append(res.Quarantined, Tombstone(it, floor, SystemBy))
		}
	}
	recent := map[string]bool{}
	for _, ev := range window {
		if !live[ev.ID] {
			recent[ev.ID] = true
		}
	}

	res.Live, res.Deletions = len(live), len(deleted)
	res.Triggered = res.Deletions > 0 && GateTriggered(res.Live+len(recent), res.Deletions+len(recent))
	if res.Triggered {
		kept := State{Groups: in.Groups, FloorC: in.FloorC, FloorK: in.FloorK}
		for _, it := range in.Items {
			if !it.Del || !deleted[it.ID] {
				kept.Items = append(kept.Items, it)
			}
		}
		for scope := range rollback {
			kept.SetFloor(scope, local.Floor(scope))
		}
		// Reserve slots for local live IDs. Fill any remaining slots using
		// the same rank as the ordinary merge.
		merged, _ = merge(local, kept, nowMs, kEnabled)
		sort.Slice(res.Quarantined, func(a, b int) bool { return res.Quarantined[a].ID < res.Quarantined[b].ID })
	} else {
		res.Quarantined = []Item{}
		ids := make([]string, 0, len(deleted))
		for id := range deleted {
			ids = append(ids, id)
		}
		sort.Strings(ids)
		for _, id := range ids {
			window = append(window, DeletionEvent{AtMs: nowMs, ID: id})
		}
	}
	res.State = Normalize(merged)
	return res, window
}

// ParseWireVersion extracts a PinSync message version and type. Unsupported
// versions must be skipped before any peer state or synchronization loop work.
func ParseWireVersion(raw []byte) (int, string, bool) {
	var h struct {
		V int    `json:"v"`
		T string `json:"t"`
	}
	if json.Unmarshal(raw, &h) != nil || !AcceptWireVersion(h.V) {
		return h.V, h.T, false
	}
	return h.V, h.T, true
}

// ---------------------------------------------------------------- messages (§18.8)

// ScopeDigest is one entry of digest.sc.
type ScopeDigest struct {
	N int    `json:"n"`
	H string `json:"h"`
}

// DigestMsg is `t:"digest"`. K is nil when scope k is not enabled.
type DigestMsg struct {
	V  int    `json:"v"`
	T  string `json:"t"`
	Sc struct {
		C ScopeDigest  `json:"c"`
		K *ScopeDigest `json:"k,omitempty"`
	} `json:"sc"`
}

// NewDigestMsg builds the digest message of a replica.
func NewDigestMsg(s State, kEnabled bool) DigestMsg {
	m := DigestMsg{V: Version, T: "digest"}
	m.Sc.C.N, m.Sc.C.H = Digest(s, ScopeCommon)
	if kEnabled {
		k := ScopeDigest{}
		k.N, k.H = Digest(s, ScopeSecret)
		m.Sc.K = &k
	}
	return m
}

// IndexMsg is `t:"index"`: one scope, floor and tuples [id, rev, by, del(0|1), ch] sorted by id.
type IndexMsg struct {
	V int     `json:"v"`
	T string  `json:"t"`
	S string  `json:"s"`
	G [][]any `json:"g"`
	I [][]any `json:"i"`
	F int64   `json:"f"`
}

// NewIndexMsg builds the index of one scope.
func NewIndexMsg(s State, scope string) IndexMsg {
	s = s.sorted()
	m := IndexMsg{V: Version, T: "index", S: scope, G: [][]any{}, I: [][]any{}, F: s.Floor(scope)}
	d := func(b bool) int {
		if b {
			return 1
		}
		return 0
	}
	if scope == ScopeCommon {
		for _, g := range s.Groups {
			m.G = append(m.G, []any{g.ID, g.Rev, g.By, d(g.Del), g.ContentHash()})
		}
	}
	for _, it := range s.Items {
		if it.Secret == (scope == ScopeSecret) {
			m.I = append(m.I, []any{it.ID, it.Rev, it.By, d(it.Del), it.ContentHash()})
		}
	}
	return m
}

// Want lists record ids the sender asks the receiver to send back.
type Want struct {
	G []string `json:"g"`
	I []string `json:"i"`
}

// DeltaMsg is `t:"delta"`.
type DeltaMsg struct {
	V    int     `json:"v"`
	T    string  `json:"t"`
	G    []Group `json:"g"`
	I    []Item  `json:"i"`
	Want Want    `json:"want"`
	More bool    `json:"more"`
	Fc   int64   `json:"fc,omitempty"`
	Fk   int64   `json:"fk,omitempty"`
}

// NewDeltaMsg builds a delta message (nil slices become []).
func NewDeltaMsgWithFloor(g []Group, i []Item, want Want, more bool, fc, fk int64, kEnabled bool) DeltaMsg {
	m := NewDeltaMsg(g, i, want, more)
	m.Fc = fc
	if kEnabled {
		m.Fk = fk
	}
	return m
}

func NewDeltaMsg(g []Group, i []Item, want Want, more bool) DeltaMsg {
	if g == nil {
		g = []Group{}
	}
	if i == nil {
		i = []Item{}
	}
	if want.G == nil {
		want.G = []string{}
	}
	if want.I == nil {
		want.I = []string{}
	}
	return DeltaMsg{V: Version, T: "delta", G: g, I: i, Want: want, More: more}
}

// Encode is compact JSON without HTML escaping (the reference byte form;
// member order is not normative for receivers).
func Encode(v any) []byte {
	var b strings.Builder
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		panic(err)
	}
	return []byte(strings.TrimRight(b.String(), "\n"))
}

// Bucket returns the padded inner-frame size for an unpadded inner of n
// bytes (§18.2), or 0 when n exceeds the largest bucket.
func Bucket(n int) int {
	for _, b := range TextBuckets {
		if n <= b {
			return b
		}
	}
	return 0
}

// ---------------------------------------------------------------- .pcvault v1 (§18.13)

// Vault file constants. The cipher is fixed by v = 1: AES-256-GCM with the
// constant AAD VaultAAD (salt and iterations are bound through the key).
const (
	VaultFormat  = "pcvault"
	VaultKDF     = "PBKDF2-SHA256" // PBKDF2 with HMAC-SHA256 (RFC 8018)
	VaultAAD     = "PCVAULT1"
	VaultIter    = 600000
	VaultMaxIter = 2000000
)

// PBKDF2SHA256 is RFC 8018 PBKDF2 with HMAC-SHA256 (hand-written: the relay
// module targets Go 1.22, crypto/pbkdf2 needs 1.24).
func PBKDF2SHA256(password, salt []byte, iter, dkLen int) []byte {
	prf := hmac.New(sha256.New, password)
	var out []byte
	for block := uint32(1); len(out) < dkLen; block++ {
		prf.Reset()
		prf.Write(salt)
		var ib [4]byte
		binary.BigEndian.PutUint32(ib[:], block)
		prf.Write(ib[:])
		u := prf.Sum(nil)
		t := append([]byte{}, u...)
		for i := 1; i < iter; i++ {
			prf.Reset()
			prf.Write(u)
			u = prf.Sum(u[:0])
			for j := range t {
				t[j] ^= u[j]
			}
		}
		out = append(out, t...)
	}
	return out[:dkLen]
}

// VaultFile is the on-disk JSON object. Field order is the reference order.
type VaultFile struct {
	Format     string `json:"format"`
	V          int    `json:"v"`
	KDF        string `json:"kdf"`
	Iterations int    `json:"iterations"`
	Salt       string `json:"salt"`
	Nonce      string `json:"nonce"`
	Payload    string `json:"payload"`
}

// VaultPlain is the decrypted payload: live records only. Sc lists the scopes
// the export covers ("c" always; "k" when secret items were included).
type VaultPlain struct {
	V          int      `json:"v"`
	ExportedAt int64    `json:"exported_at"`
	Sc         []string `json:"sc"`
	G          []Group  `json:"g"`
	I          []Item   `json:"i"`
}

func gcm(key []byte) cipher.AEAD {
	blk, err := aes.NewCipher(key)
	if err != nil {
		panic(err)
	}
	a, err := cipher.NewGCM(blk)
	if err != nil {
		panic(err)
	}
	return a
}

// SealVault encrypts plaintext. password is the UTF-8 encoding of the
// NFC-normalized passphrase; salt is 16 bytes, nonce 12 bytes.
func SealVault(password, salt, nonce, plaintext []byte, iterations int) VaultFile {
	key := PBKDF2SHA256(password, salt, iterations, 32)
	ct := gcm(key).Seal(nil, nonce, plaintext, []byte(VaultAAD))
	return VaultFile{VaultFormat, 1, VaultKDF, iterations, B64u(salt), B64u(nonce), B64u(ct)}
}

// Vault errors. ErrVaultAuth covers a wrong passphrase and any tampering.
var (
	ErrVaultFormat = errors.New("pinsync: bad .pcvault")
	ErrVaultAuth   = errors.New("pinsync: wrong passphrase or corrupted .pcvault")
)

func decB64u(s string, n int) ([]byte, bool) {
	if strings.ContainsAny(s, "=+/ \t\r\n") {
		return nil, false
	}
	b, err := base64.RawURLEncoding.DecodeString(s)
	if err != nil || (n >= 0 && len(b) != n) {
		return nil, false
	}
	return b, true
}

var vaultFields = []string{"format", "v", "kdf", "iterations", "salt", "nonce", "payload"}

// OpenVault parses and decrypts a .pcvault file with the §18.13 reader rules
// (exactly the seven members, v = 1, 600000 ≤ iterations ≤ 2000000).
func OpenVault(file, password []byte) ([]byte, error) {
	if len(file) > VaultMaxFileBytes {
		return nil, ErrVaultFormat
	}
	var top map[string]json.RawMessage
	if json.Unmarshal(file, &top) != nil || len(top) != len(vaultFields) {
		return nil, ErrVaultFormat
	}
	for _, k := range vaultFields {
		if _, ok := top[k]; !ok {
			return nil, ErrVaultFormat
		}
	}
	var f VaultFile
	if json.Unmarshal(file, &f) != nil {
		return nil, ErrVaultFormat
	}
	if f.Format != VaultFormat || f.V != 1 || f.KDF != VaultKDF || f.Iterations < VaultIter || f.Iterations > VaultMaxIter {
		return nil, ErrVaultFormat
	}
	salt, ok1 := decB64u(f.Salt, 16)
	nonce, ok2 := decB64u(f.Nonce, 12)
	ct, ok3 := decB64u(f.Payload, -1)
	if !ok1 || !ok2 || !ok3 || len(ct) < 16 {
		return nil, ErrVaultFormat
	}
	key := PBKDF2SHA256(password, salt, f.Iterations, 32)
	pt, err := gcm(key).Open(nil, nonce, ct, []byte(VaultAAD))
	if err != nil {
		return nil, ErrVaultAuth
	}
	return pt, nil
}
