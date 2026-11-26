package pinsync

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"reflect"
	"strings"
	"testing"

	"polaclip-relay/internal/v3proto"
)

// vectorsPath is spec/pin-sync-vectors.json relative to this package directory.
const vectorsPath = "../../../spec/pin-sync-vectors.json"

// go test ./internal/pinsync -run TestVectors -update   rewrites the file.
var update = flag.Bool("update", false, "rewrite spec/pin-sync-vectors.json from the reference implementation")

// ---------------------------------------------------------------- fixtures

const (
	t0   = int64(1764057600000) // 2025-11-25T08:00:00Z in ms (= §14 ts × 1000)
	devA = "a0a1a2a3a4a5a6a7a8a9aaabacadaeaf"
	devB = "c0c1c2c3c4c5c6c7c8c9cacbcccdcecf"
	devC = "d0d1d2d3d4d5d6d7d8d9dadbdcdddedf"
)

// gid / iid make readable ids: 0x67 = 'g', 0x69 = 'i'.
func gid(n int) string { return fmt.Sprintf("67%06x-0000-4000-8000-000000000000", n) }
func iid(n int) string { return fmt.Sprintf("69%06x-0000-4000-8000-000000000000", n) }

// created is the fixture creation time of item n: one hour before t0, n seconds apart.
func created(n int) int64 { return t0 - 3600000 + int64(n)*1000 }

func grp(n int, rev int64, by, name, color string) Group {
	return Group{ID: gid(n), Rev: rev, By: by, Name: name, Color: color, Ord: int64(n)}
}
func gtomb(n int, rev int64, by string) Group { return Group{ID: gid(n), Rev: rev, By: by, Del: true} }

func item(n int, rev int64, by, g, title, text string) Item {
	return Item{ID: iid(n), Rev: rev, By: by, Gid: g, Title: title, Text: text, Cat: created(n), Ord: int64(n)}
}
func secret(n int, rev int64, by, g, title, text string) Item {
	it := item(n, rev, by, g, title, text)
	it.Secret = true
	return it
}
func itomb(n int, rev int64, by string, sec bool) Item {
	return Item{ID: iid(n), Rev: rev, By: by, Del: true, Secret: sec}
}

func st(g []Group, i []Item) State {
	if g == nil {
		g = []Group{}
	}
	if i == nil {
		i = []Item{}
	}
	return State{Groups: g, Items: i}
}

func gs(g ...Group) []Group { return g }
func is(i ...Item) []Item   { return i }

// ---------------------------------------------------------------- document

type scopeDigests struct {
	C ScopeDigest `json:"c"`
	K ScopeDigest `json:"k"`
}

func digests(s State) scopeDigests {
	var d scopeDigests
	d.C.N, d.C.H = Digest(s, ScopeCommon)
	d.K.N, d.K.H = Digest(s, ScopeSecret)
	return d
}

type digestVec struct {
	ID        string   `json:"id"`
	Name      string   `json:"name"`
	Scope     string   `json:"scope"`
	State     State    `json:"state"`
	Lines     []string `json:"lines"`
	Canonical string   `json:"canonical"`
	SHA256Hex string   `json:"sha256_hex"`
	N         int      `json:"n"`
	H         string   `json:"h"`
}

type mergeVec struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	NowMs    int64  `json:"now_ms"`
	KEnabled bool   `json:"k_enabled"`
	Local    State  `json:"local"`
	Incoming State  `json:"incoming"`
	Expect   State  `json:"expect"`
	Drops    []Drop `json:"drops"`
}

type effective struct {
	ID           string `json:"id"`
	Gid          string `json:"gid"`
	EffectiveGid string `json:"effective_gid"`
}

type orphanStep struct {
	Note      string       `json:"note"`
	Incoming  State        `json:"incoming"`
	Expect    State        `json:"expect"`
	Effective []effective  `json:"effective"`
	Digests   scopeDigests `json:"digests"`
}

type orphanVec struct {
	ID       string       `json:"id"`
	Name     string       `json:"name"`
	NowMs    int64        `json:"now_ms"`
	KEnabled bool         `json:"k_enabled"`
	Local    State        `json:"local"`
	Steps    []orphanStep `json:"steps"`
}

type moveVec struct {
	ID              string       `json:"id"`
	Name            string       `json:"name"`
	NowMs           int64        `json:"now_ms"`
	Self            string       `json:"self"`
	Before          State        `json:"before"`
	OldID           string       `json:"old_id"`
	NewID           string       `json:"new_id"`
	ToGid           string       `json:"to_gid"`
	ToSecret        bool         `json:"to_secret"`
	ExpectTombstone Item         `json:"expect_tombstone"`
	ExpectCreated   Item         `json:"expect_created"`
	After           State        `json:"after"`
	DigestsBefore   scopeDigests `json:"digests_before"`
	DigestsAfter    scopeDigests `json:"digests_after"`
}

type dedupVec struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	State       State  `json:"state"`
	Expect      State  `json:"expect"`
	Synthesized []Item `json:"synthesized"`
}

type gcGen struct {
	Count    int    `json:"count"`
	IDFormat string `json:"id_format"`
	RevBase  int64  `json:"rev_base"`
	RevStep  int64  `json:"rev_step"`
	By       string `json:"by"`
	Secret   bool   `json:"secret"`
	Note     string `json:"note"`
}

type gcVec struct {
	ID            string       `json:"id"`
	Name          string       `json:"name"`
	Max           int          `json:"max"`
	Generate      []gcGen      `json:"generate"`
	ExpectRemoved []string     `json:"expect_removed_ids"`
	DigestsBefore scopeDigests `json:"digests_before"`
	DigestsAfter  scopeDigests `json:"digests_after"`
	Live          []Item       `json:"live,omitempty"`
	ExpectLive    []Item       `json:"expect_live,omitempty"`
	ExpectFloorC  int64        `json:"expect_fc,omitempty"`
}

type gateRow struct {
	Live      int  `json:"live"`
	Deletions int  `json:"deletions"`
	Triggered bool `json:"triggered"`
}

type gateScenario struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	NowMs       int64  `json:"now_ms"`
	KEnabled    bool   `json:"k_enabled"`
	Local       State  `json:"local"`
	Incoming    State  `json:"incoming"`
	Live        int    `json:"live"`
	Deletions   int    `json:"deletions"`
	Triggered   bool   `json:"triggered"`
	Quarantined []Item `json:"quarantined"`
	Expect      State  `json:"expect"`
}

type wireMsg struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Type        string `json:"t"`
	Body        string `json:"body"`
	BodyLen     int    `json:"body_len"`
	HeaderJSON  string `json:"header_json"`
	UnpaddedLen int    `json:"inner_unpadded_len"`
	Bucket      int    `json:"inner_padded_len"`
}

type wireEnvelope struct {
	ID            string `json:"id"`
	Name          string `json:"name"`
	Message       string `json:"message"`
	ContentKeyHex string `json:"content_key_hex"`
	AAD           string `json:"aad"`
	HeaderJSON    string `json:"header_json"`
	InnerSHA256   string `json:"inner_sha256_hex"`
	InnerLen      int    `json:"inner_len"`
	Nonce         string `json:"nonce"`
	Ciphertext    string `json:"ciphertext"`
	EnvelopeJSON  string `json:"envelope_json"`
}

type kdfVec struct {
	ID          string `json:"id"`
	PasswordHex string `json:"password_hex"`
	SaltHex     string `json:"salt_hex"`
	Iter        int    `json:"iterations"`
	DKLen       int    `json:"dk_len"`
	DKHex       string `json:"dk_hex"`
	Note        string `json:"note"`
}

type vaultNeg struct {
	ID       string `json:"id"`
	Desc     string `json:"desc"`
	Password string `json:"password"`
	File     string `json:"file"`
	Expect   string `json:"expect"` // "auth_fail" | "format_reject"
}

type vaultVec struct {
	Password      string     `json:"password"`
	PasswordNFD   string     `json:"password_nfd_input"`
	PasswordHex   string     `json:"password_utf8_hex"`
	SaltHex       string     `json:"salt_hex"`
	NonceHex      string     `json:"nonce_hex"`
	Iter          int        `json:"iterations"`
	KeyHex        string     `json:"key_hex"`
	AAD           string     `json:"aad"`
	Plaintext     string     `json:"plaintext"`
	PlaintextSHA  string     `json:"plaintext_sha256_hex"`
	File          string     `json:"file"`
	FileSHA       string     `json:"file_sha256_hex"`
	KDF           []kdfVec   `json:"kdf"`
	Negative      []vaultNeg `json:"negative"`
	NegativeNotes string     `json:"negative_note"`
}

type trackerStep struct {
	Op        string `json:"op"`
	Peer      string `json:"peer,omitempty"`
	Peer2     string `json:"peer2,omitempty"`
	Typ       string `json:"typ,omitempty"`
	ID        string `json:"id,omitempty"`
	CH        string `json:"ch,omitempty"`
	Digest    string `json:"digest,omitempty"`
	Epoch     uint32 `json:"epoch,omitempty"`
	HasK      bool   `json:"has_k,omitempty"`
	Now       int64  `json:"now_ms,omitempty"`
	Rev       int64  `json:"rev,omitempty"`
	By        string `json:"by,omitempty"`
	LocalLive int    `json:"local_live,omitempty"`
	MaxCap    int    `json:"max_cap,omitempty"`
	Want      bool   `json:"want"`
}
type trackerVec struct {
	ID    string        `json:"id"`
	Name  string        `json:"name"`
	Steps []trackerStep `json:"steps"`
}

type constants struct {
	MaxItems              int    `json:"PIN_MAX_ITEMS"`
	MaxGroups             int    `json:"PIN_MAX_GROUPS"`
	MaxTombstones         int    `json:"PIN_MAX_TOMBSTONES_PER_SCOPE"`
	MaxItemTextBytes      int    `json:"PIN_MAX_ITEM_TEXT_BYTES"`
	MaxTitleBytes         int    `json:"PIN_MAX_TITLE_BYTES"`
	MaxGroupNameBytes     int    `json:"PIN_MAX_GROUP_NAME_BYTES"`
	MaxSrcBytes           int    `json:"PIN_MAX_SRC_BYTES"`
	MaxMsgBytes           int    `json:"PIN_MAX_MSG_BYTES"`
	MaxBatchMessages      int    `json:"PIN_MAX_BATCH_MESSAGES"`
	FutureSkewMs          int    `json:"PIN_FUTURE_SKEW_MS"`
	SystemBy              string `json:"PIN_SYSTEM_BY"`
	TextBuckets           []int  `json:"PIN_TEXT_BUCKETS"`
	RateMaxPerMin         int    `json:"PIN_RATE_MAX_PER_MIN"`
	Backoff429Sec         int    `json:"PIN_429_BACKOFF_SECONDS"`
	GateMinDeletes        int    `json:"PIN_GATE_MIN_DELETES"`
	GatePercent           int    `json:"PIN_GATE_PERCENT"`
	TTLSeconds            int    `json:"PIN_TTL_SECONDS"`
	VaultIter             int    `json:"PCVAULT_ITERATIONS"`
	VaultMaxIter          int    `json:"PCVAULT_MAX_ITERATIONS"`
	VaultMinPassphraseLen int    `json:"PCVAULT_MIN_PASSPHRASE_LEN"`
	VaultMaxFileBytes     int    `json:"PCVAULT_MAX_FILE_BYTES"`
	VaultAAD              string `json:"PCVAULT_AAD"`
}

type doc struct {
	Schema    string    `json:"schema"`
	Protocol  int       `json:"protocol"`
	PinSync   int       `json:"pinsync"`
	Spec      string    `json:"spec"`
	Generator string    `json:"generator"`
	Notes     []string  `json:"notes"`
	Constants constants `json:"constants"`
	Devices   struct {
		A      string `json:"A"`
		B      string `json:"B"`
		C      string `json:"C"`
		System string `json:"system"`
		Note   string `json:"note"`
	} `json:"devices"`
	Digest      []digestVec `json:"digest"`
	Merge       []mergeVec  `json:"merge"`
	Orphan      []orphanVec `json:"orphan"`
	ScopeMove   []moveVec   `json:"scope_move"`
	Dedup       []dedupVec  `json:"dedup"`
	TombstoneGC []gcVec     `json:"tombstone_gc"`
	BulkGate    struct {
		Formula   string         `json:"formula"`
		Table     []gateRow      `json:"table"`
		Scenarios []gateScenario `json:"scenarios"`
	} `json:"bulk_gate"`
	Wire struct {
		Messages []wireMsg      `json:"messages"`
		Envelope []wireEnvelope `json:"envelopes"`
	} `json:"wire"`
	PCVault       vaultVec     `json:"pcvault"`
	PeerK         []trackerVec `json:"peer_k"`
	Mismatch      []trackerVec `json:"mismatch"`
	Inflight      []trackerVec `json:"inflight"`
	LimitSuppress []trackerVec `json:"limit_suppress"`
}

// ---------------------------------------------------------------- builder

type builder struct{ t *testing.T }

func (b builder) eq(what string, got, want any) {
	b.t.Helper()
	if !reflect.DeepEqual(got, want) {
		g, _ := json.Marshal(got)
		w, _ := json.Marshal(want)
		b.t.Fatalf("%s:\n got  %s\n want %s", what, g, w)
	}
}

func seq(from, to byte) []byte {
	var out []byte
	for x := int(from); x <= int(to); x++ {
		out = append(out, byte(x))
	}
	return out
}

// populated is the shared fixture: one custom group, two plain items, two
// secret items (one in the built-in secret group, one in the custom group).
func populated() State {
	home := item(1, t0+2000, devA, GroupCommon, "Home address", "1 Infinite Loop, Cupertino")
	home.Src = "MacBook · Safari"
	return st(
		gs(grp(1, t0+1000, devB, "Work", "#3D8FFF")),
		is(
			home,
			item(2, t0+3000, devB, gid(1), "部署命令", "ssh deploy@staging.example.com"),
			secret(3, t0+4000, devA, GroupSecret, "API key", "sk-test-0123456789abcdef"),
			secret(4, t0+5000, devC, gid(1), "DB password", "correct horse battery staple"),
		))
}

// withTombstones adds one group tombstone and one item tombstone per scope.
func withTombstones() State {
	s := populated()
	s.Groups = append(s.Groups, gtomb(2, t0+6000, devA))
	s.Items = append(s.Items, itomb(5, t0+7000, devB, false), itomb(6, t0+8000, devC, true))
	return s
}

func (b builder) digest() []digestVec {
	mk := func(id, name, scope string, s State, wantN int, wantLines []string) digestVec {
		lines := DigestLines(s, scope)
		if lines == nil {
			lines = []string{}
		}
		hashes := map[string]string{}
		for _, g := range s.Groups {
			hashes["g\t"+g.ID] = g.ContentHash()
		}
		for _, it := range s.Items {
			hashes["i\t"+it.ID] = it.ContentHash()
		}
		for i, row := range wantLines {
			fields := strings.SplitN(row, "\t", 3)
			if len(fields) == 3 {
				wantLines[i] = row + "\t" + hashes[fields[0]+"\t"+fields[1]]
			}
		}
		b.eq(id+" lines", lines, wantLines)
		can := Canonical(lines)
		sum := sha256.Sum256([]byte(can))
		n, h := Digest(s, scope)
		b.eq(id+" n", n, wantN)
		return digestVec{id, name, scope, s, lines, can, hex.EncodeToString(sum[:]), n, h}
	}
	line := func(typ, id string, rev int64, by string, del int) string {
		return fmt.Sprintf("%s\t%s\t%d\t%s\t%d", typ, id, rev, by, del)
	}
	out := []digestVec{
		mk("D1", "empty scope c", ScopeCommon, st(nil, nil), 0, []string{}),
		mk("D2", "empty scope k", ScopeSecret, st(nil, nil), 0, []string{}),
		mk("D3", "populated scope c: every group + items with secret=false", ScopeCommon, populated(), 3, []string{
			line("g", gid(1), t0+1000, devB, 0),
			line("i", iid(1), t0+2000, devA, 0),
			line("i", iid(2), t0+3000, devB, 0),
		}),
		mk("D4", "populated scope k: items with secret=true (regardless of gid), no groups", ScopeSecret, populated(), 2, []string{
			line("i", iid(3), t0+4000, devA, 0),
			line("i", iid(4), t0+5000, devC, 0),
		}),
		mk("D5", "scope c with a group tombstone and an item tombstone", ScopeCommon, withTombstones(), 5, []string{
			line("g", gid(1), t0+1000, devB, 0),
			line("g", gid(2), t0+6000, devA, 1),
			line("i", iid(1), t0+2000, devA, 0),
			line("i", iid(2), t0+3000, devB, 0),
			line("i", iid(5), t0+7000, devB, 1),
		}),
		mk("D6", "scope k with an item tombstone (a tombstone keeps `secret`, which fixes its scope)", ScopeSecret, withTombstones(), 3, []string{
			line("i", iid(3), t0+4000, devA, 0),
			line("i", iid(4), t0+5000, devC, 0),
			line("i", iid(6), t0+8000, devC, 1),
		}),
	}
	floorState := st(gs(grp(1, 9, devA, "公", "#AABBCC")), is(item(1, 8, devA, GroupCommon, "", "é\n:")))
	floorState.FloorC = 7
	groupPreimage := "g\n0\n3:公\n7:#AABBCC\n1\n"
	itemPreimage := "i\n0\n0\n6:common\n0:\n4:é\n:\n0:\n1764054001000\n1\n"
	gHash, iHash := sha256.Sum256([]byte(groupPreimage)), sha256.Sum256([]byte(itemPreimage))
	b.eq("D7 group hash", floorState.Groups[0].ContentHash(), B64u(gHash[:]))
	b.eq("D7 item hash", floorState.Items[0].ContentHash(), B64u(iHash[:]))
	out = append(out, mk("D7", "common floor and UTF-8 byte-length prefixed content with embedded newline", ScopeCommon, floorState, 3,
		[]string{"f\t7", line("g", gid(1), 9, devA, 0), line("i", iid(1), 8, devA, 0)}))

	// the empty digest is SHA-256("")
	b.eq("D1 h", out[0].H, "47DEQpj8HBSa-_TImW-5JCeuQeRkm5NMpJWZG3hSuFU")
	b.eq("D2 h", out[1].H, out[0].H)
	return out
}

func (b builder) merge() []mergeVec {
	mk := func(id, name string, now int64, k bool, local, in, want State, wantDrops []Drop) mergeVec {
		got, drops := Merge(local, in, now, k)
		if wantDrops == nil {
			wantDrops = []Drop{}
		}
		b.eq(id+" state", got, want.sorted())
		b.eq(id+" drops", drops, wantDrops)
		return mergeVec{id, name, now, k, local, in, got, drops}
	}
	now := t0 + 100000
	base := item(1, t0+1000, devB, GroupCommon, "note", "v1")
	var out []mergeVec

	hi := item(1, t0+2000, devA, GroupCommon, "note", "v2 from A")
	out = append(out, mk("M1", "higher rev wins even though its `by` is smaller", now, true,
		st(nil, is(base)), st(nil, is(hi)), st(nil, is(hi)), nil))

	lo := item(1, t0+500, devC, GroupCommon, "note", "stale from C")
	out = append(out, mk("M2", "lower rev loses even though its `by` is larger", now, true,
		st(nil, is(base)), st(nil, is(lo)), st(nil, is(base)), nil))

	eqA := item(1, t0+1000, devA, GroupCommon, "note", "same rev from A")
	eqC := item(1, t0+1000, devC, GroupCommon, "note", "same rev from C")
	out = append(out, mk("M3", "equal rev: bytewise larger `by` wins (incoming C > local B)", now, true,
		st(nil, is(base)), st(nil, is(eqC)), st(nil, is(eqC)), nil))
	out = append(out, mk("M4", "equal rev: bytewise smaller `by` loses (incoming A < local B)", now, true,
		st(nil, is(base)), st(nil, is(eqA)), st(nil, is(base)), nil))

	out = append(out, mk("M5", "identical (rev, by) is the same version: no-op", now, true,
		st(nil, is(base)), st(nil, is(base)), st(nil, is(base)), nil))

	tNew := itomb(1, t0+1500, devA, false)
	out = append(out, mk("M6", "tombstone beats an older edit", now, true,
		st(nil, is(base)), st(nil, is(tNew)), st(nil, is(tNew)), nil))
	out = append(out, mk("M7", "older edit does not undo a newer tombstone", now, true,
		st(nil, is(tNew)), st(nil, is(base)), st(nil, is(tNew)), nil))

	revive := item(1, t0+9000, devC, GroupCommon, "note", "edited after the delete")
	out = append(out, mk("M8", "newer edit resurrects an older tombstone", now, true,
		st(nil, is(tNew)), st(nil, is(revive)), st(nil, is(revive)), nil))

	g1 := grp(1, t0+1000, devA, "Work", "#3D8FFF")
	g1b := grp(1, t0+1000, devB, "Office", "#2BB673")
	g2t := gtomb(2, t0+3000, devA)
	g2 := grp(2, t0+2000, devC, "Travel", "#F5A623")
	out = append(out, mk("M9", "groups use the same LWW: tie on rev → larger `by`; tombstone beats older edit", now, true,
		st(gs(g1, g2), nil), st(gs(g1b, g2t), nil), st(gs(g1b, g2t), nil), nil))

	atLimit := item(2, now+FutureSkewMs, devA, GroupCommon, "", "rev = now + 600000 (accepted)")
	over := item(3, now+FutureSkewMs+1, devA, GroupCommon, "", "rev = now + 600001 (ignored)")
	overEdit := item(1, now+FutureSkewMs+1, devC, GroupCommon, "note", "future edit of an existing item (ignored)")
	overGroup := grp(3, now+FutureSkewMs+1, devA, "Future", "#9B6CFF")
	out = append(out, mk("M10", "future-clock guard: rev > now + 600000 ms is ignored, rev = now + 600000 is accepted", now, true,
		st(nil, is(base)), st(gs(overGroup), is(atLimit, over, overEdit)), st(nil, is(base, atLimit)),
		[]Drop{{"g", gid(3), DropFuture}, {"i", iid(3), DropFuture}, {"i", iid(1), DropFuture}}))

	sec := secret(4, t0+2000, devA, GroupSecret, "token", "s3cr3t")
	plain := item(5, t0+2000, devA, GroupCommon, "", "plain")
	out = append(out, mk("M11", "scope k not enabled: secret=true records are dropped, the rest applies", now, false,
		st(nil, is(base)), st(nil, is(sec, plain)), st(nil, is(base, plain)),
		[]Drop{{"i", iid(4), DropScopeOff}}))
	out = append(out, mk("M12", "scope k enabled: the same delta applies in full", now, true,
		st(nil, is(base)), st(nil, is(sec, plain)), st(nil, is(base, sec, plain)), nil))

	flipped := base
	flipped.Rev, flipped.By, flipped.Secret = t0+5000, devC, true
	flippedTomb := itomb(1, t0+5000, devC, true)
	out = append(out, mk("M13", "`secret` of an existing id never changes: a record that flips it is dropped (cross-scope moves re-ID instead)", now, true,
		st(nil, is(base)), st(nil, is(flipped)), st(nil, is(base)),
		[]Drop{{"i", iid(1), DropSecret}}))
	out = append(out, mk("M14", "a tombstone with the other `secret` value is dropped too", now, true,
		st(nil, is(base)), st(nil, is(flippedTomb)), st(nil, is(base)),
		[]Drop{{"i", iid(1), DropSecret}}))

	ok := item(9, t0+2000, devA, GroupCommon, "", "the only valid record")
	badSecretGroup := item(10, t0+2000, devA, GroupSecret, "", "gid secret but secret=false")
	badUpper := item(11, t0+2000, devA, GroupCommon, "", "uppercase id")
	badUpper.ID = "6900000B-0000-4000-8000-000000000000"
	badTomb := itomb(12, t0+2000, devA, false)
	badTomb.Text = "tombstone carrying payload"
	badEmpty := item(13, t0+2000, devA, GroupCommon, "", "")
	badRev := item(14, 0, devA, GroupCommon, "", "rev 0")
	badBy := item(15, t0+2000, "A0A1A2A3A4A5A6A7A8A9AAABACADAEAF", GroupCommon, "", "uppercase by")
	badGid := item(16, t0+2000, devA, "work", "", "gid is neither built-in nor a uuid")
	badCat := item(17, t0+2000, devA, GroupCommon, "", "negative cat")
	badCat.Cat = -1
	badBuiltin := Group{ID: GroupCommon, Rev: t0 + 2000, By: devA, Name: "常用", Color: "#3D8FFF"}
	badColor := grp(4, t0+2000, devA, "Lower", "#3d8fff")
	badName := grp(5, t0+2000, devA, "", "#3D8FFF")
	out = append(out, mk("M15", "invalid records are dropped one by one; the valid record in the same delta still applies", now, true,
		st(nil, nil),
		st(gs(badBuiltin, badColor, badName), is(ok, badSecretGroup, badUpper, badTomb, badEmpty, badRev, badBy, badGid, badCat)),
		st(nil, is(ok)),
		[]Drop{{"g", GroupCommon, DropInvalid}, {"g", gid(4), DropInvalid}, {"g", gid(5), DropInvalid},
			{"i", iid(10), DropInvalid}, {"i", badUpper.ID, DropInvalid}, {"i", iid(12), DropInvalid}, {"i", iid(13), DropInvalid},
			{"i", iid(14), DropInvalid}, {"i", iid(15), DropInvalid}, {"i", iid(16), DropInvalid}, {"i", iid(17), DropInvalid}}))
	sameA := item(1, 7, devA, GroupCommon, "a", "first")
	sameB := sameA
	sameB.Text = "second"
	winner := sameA
	if sameB.ContentHash() > sameA.ContentHash() {
		winner = sameB
	}
	tieA, tieB, tieWant := st(nil, is(sameA)), st(nil, is(sameB)), st(nil, is(winner))
	out = append(out, mk("M16", "same rev and by: the larger ASCII content hash wins in both directions", now, true, tieA, tieB, tieWant, nil))
	mk("M16 reverse", "", now, true, tieB, tieA, tieWant, nil)

	floored := st(nil, nil)
	floored.FloorC = 9
	stale := st(nil, is(item(2, 3, devA, GroupCommon, "", "old")))
	out = append(out, mk("M17", "stale live item cannot resurrect after tombstone eviction; reverse merge prunes it", now, true, floored, stale, floored, []Drop{{"i", iid(2), DropStaleFloor}}))
	mk("M17 reverse", "", now, true, stale, floored, floored, nil)
	mk("M17 future floor", "", now, true, stale, State{FloorC: now + FutureSkewMs + 1}, stale, []Drop{{"f", ScopeCommon, DropFuture}})
	mk("M17 disabled secret floor", "", now, false, stale, State{FloorK: now}, stale, []Drop{{"f", ScopeSecret, DropScopeOff}})

	// Cap preservation: each peer keeps all 250 local live items and admits 150 incoming items.
	cappedItems := func(start int, rev int64, by string) State {
		s := st(nil, nil)
		for n := start; n < start+250; n++ {
			s.Items = append(s.Items, item(n, rev, by, GroupCommon, "", fmt.Sprintf("cap-%d", n)))
		}
		return s
	}
	a, z := cappedItems(1, 1, devA), cappedItems(1001, 2, devB)
	forwardState, forwardDrops := Merge(a, z, now, true)
	forward := mk("M18", "cap preserves all local live items and admits deterministic incoming prefix", now, true, a, z, forwardState, forwardDrops)
	reverseState, reverseDrops := Merge(z, a, now, true)
	reverse := mk("M19", "reverse cap preserves the other peer local live items", now, true, z, a, reverseState, reverseDrops)
	b.eq("M18/M19 local preservation", len(forward.Expect.Items), 400)
	out = append(out, forward, reverse)

	withFloors := st(nil, is(base, sec))
	withFloors.FloorC, withFloors.FloorK = 1, 2
	futureFloors := State{FloorC: now + FutureSkewMs + 1, FloorK: now + FutureSkewMs + 2}
	out = append(out, mk("M20", "future common and secret floors leave both local floors and live items untouched",
		now, true, withFloors, futureFloors, withFloors,
		[]Drop{{"f", ScopeCommon, DropFuture}, {"f", ScopeSecret, DropFuture}}))

	return out
}

func effectiveOf(s State) []effective {
	out := []effective{}
	for _, it := range s.sorted().Items {
		if !it.Del {
			out = append(out, effective{it.ID, it.Gid, EffectiveGid(s, it)})
		}
	}
	return out
}

func (b builder) orphan() []orphanVec {
	now := t0 + 100000
	g1 := grp(1, t0+1000, devA, "Work", "#3D8FFF")
	g2 := grp(2, t0+1000, devA, "Travel", "#F5A623")
	i1 := item(1, t0+2000, devA, gid(1), "", "in Work")
	i2 := item(2, t0+2000, devA, gid(2), "", "in Travel")
	i3 := item(3, t0+2000, devA, gid(9), "", "its group record never arrived")
	i4 := secret(4, t0+2000, devA, gid(1), "", "secret item in Work")
	i5 := secret(5, t0+2000, devA, GroupSecret, "", "in the built-in secret group")
	i6 := itomb(6, t0+2000, devA, false)
	local := st(gs(g1, g2), is(i1, i2, i3, i4, i5, i6))

	step := func(note string, cur, in State, want []effective) (orphanStep, State) {
		next, drops := Merge(cur, in, now, true)
		b.eq("orphan drops", drops, []Drop{})
		eff := effectiveOf(next)
		b.eq("orphan "+note, eff, want)
		// relocation is a view: no item record changes, so neither do item lines
		b.eq("orphan items untouched "+note, next.Items, cur.sorted().Items)
		return orphanStep{note, in, next, eff, digests(next)}, next
	}
	var v orphanVec
	v.ID, v.Name, v.NowMs, v.KEnabled, v.Local = "O1", "group tombstone relocates its items to \"common\" as a read-time view; item records (rev, by, gid) are NOT rewritten", now, true, local
	s0, cur := step("initial view: an item whose gid names no known group already shows in common", local, st(nil, nil), []effective{
		{iid(1), gid(1), gid(1)}, {iid(2), gid(2), gid(2)}, {iid(3), gid(9), GroupCommon},
		{iid(4), gid(1), gid(1)}, {iid(5), GroupSecret, GroupSecret}})
	s1, cur := step("group Work is tombstoned: its items (secret or not) show in common, stored gid unchanged", cur,
		st(gs(gtomb(1, t0+5000, devB)), nil), []effective{
			{iid(1), gid(1), GroupCommon}, {iid(2), gid(2), gid(2)}, {iid(3), gid(9), GroupCommon},
			{iid(4), gid(1), GroupCommon}, {iid(5), GroupSecret, GroupSecret}})
	s2, _ := step("a newer edit resurrects the group: the items are back in it", cur,
		st(gs(grp(1, t0+9000, devC, "Work (restored)", "#3D8FFF")), nil), []effective{
			{iid(1), gid(1), gid(1)}, {iid(2), gid(2), gid(2)}, {iid(3), gid(9), GroupCommon},
			{iid(4), gid(1), gid(1)}, {iid(5), GroupSecret, GroupSecret}})
	v.Steps = []orphanStep{s0, s1, s2}
	return []orphanVec{v}
}

func (b builder) scopeMove() []moveVec {
	mk := func(id, name string, now int64, before State, oldN, newN int, toGid string, toSecret bool, wantTomb, wantNew Item) moveVec {
		var old Item
		for _, it := range before.Items {
			if it.ID == iid(oldN) {
				old = it
			}
		}
		tombstone, created := MoveScope(old, iid(newN), toGid, toSecret, now, devA)
		b.eq(id+" tombstone", tombstone, wantTomb)
		b.eq(id+" created", created, wantNew)
		if !tombstone.Valid() || !created.Valid() {
			b.t.Fatalf("%s: produced an invalid record", id)
		}
		after, drops := Merge(before, st(nil, is(tombstone, created)), now, true)
		b.eq(id+" drops", drops, []Drop{})
		return moveVec{id, name, now, devA, before, old.ID, created.ID, toGid, toSecret, tombstone, created, after,
			digests(before), digests(after)}
	}
	s := populated()
	now := t0 + 60000
	var out []moveVec
	out = append(out, mk("X1", "c → k: a plain item is marked secret and moved into the built-in secret group", now, s, 1, 101, GroupSecret, true,
		Item{ID: iid(1), Rev: now, By: devA, Del: true, Secret: false},
		Item{ID: iid(101), Rev: now, By: devA, Gid: GroupSecret, Title: "Home address", Text: "1 Infinite Loop, Cupertino", Secret: true, Src: "MacBook · Safari", Cat: created(1), Ord: 1}))
	out = append(out, mk("X2", "k → c: a secret item is declassified into the custom group", now, s, 3, 103, gid(1), false,
		Item{ID: iid(3), Rev: now, By: devA, Del: true, Secret: true},
		Item{ID: iid(103), Rev: now, By: devA, Gid: gid(1), Title: "API key", Text: "sk-test-0123456789abcdef", Secret: false, Cat: created(3), Ord: 3}))
	// local clock behind the record: rev = old.rev + 1 for both records
	late := t0 + 4500
	out = append(out, mk("X3", "writer clock behind the record: both records get rev = old.rev + 1 (k → c inside the same custom group)", late, s, 4, 104, gid(1), false,
		Item{ID: iid(4), Rev: t0 + 5001, By: devA, Del: true, Secret: true},
		Item{ID: iid(104), Rev: t0 + 5001, By: devA, Gid: gid(1), Title: "DB password", Text: "correct horse battery staple", Secret: false, Cat: created(4), Ord: 4}))
	return out
}

func (b builder) dedup() []dedupVec {
	mk := func(id, name string, s, want State, wantSynth []Item) dedupVec {
		got, synth := Dedup(s)
		b.eq(id+" state", got, want.sorted())
		b.eq(id+" synthesized", synth, wantSynth)
		again, more := Dedup(got)
		b.eq(id+" idempotent", again, got)
		b.eq(id+" idempotent synth", more, []Item{})
		return dedupVec{id, name, s, got, synth}
	}
	sys := func(n int, rev int64, sec bool) Item { return itomb(n, rev, SystemBy, sec) }
	var out []dedupVec

	a := item(1, t0+5000, devC, GroupCommon, "newer, smaller id", "same text")
	c := item(2, t0+1000, devA, GroupCommon, "older, larger id", "same text")
	out = append(out, mk("U1", "same (secret, gid, text): the larger id is tombstoned with rev = max(rev) + 1, by = PIN_SYSTEM_BY", st(nil, is(a, c)),
		st(nil, is(a, sys(2, t0+5001, false))), is(sys(2, t0+5001, false))))

	a2 := item(1, t0+1000, devA, GroupCommon, "older, smaller id survives", "same text")
	c2 := item(2, t0+5000, devC, GroupCommon, "newer, larger id is removed", "same text")
	out = append(out, mk("U2", "the survivor is chosen by id only, never by rev", st(nil, is(a2, c2)),
		st(nil, is(a2, sys(2, t0+5001, false))), is(sys(2, t0+5001, false))))

	g1 := grp(1, t0+1000, devA, "Work", "#3D8FFF")
	d1 := item(1, t0+1000, devA, gid(1), "", "dup")
	d2 := item(2, t0+3000, devB, gid(1), "", "dup")
	d3 := item(3, t0+2000, devC, gid(1), "", "dup")
	other := item(4, t0+2000, devA, GroupCommon, "", "dup")         // other gid
	title := item(5, t0+2000, devA, gid(1), "title differs", "DUP") // text differs (case)
	sec1 := secret(6, t0+2000, devA, gid(1), "", "dup")             // other scope
	sec2 := secret(7, t0+4000, devB, gid(1), "", "dup")             // dup of sec1 inside scope k
	dead := itomb(8, t0+2000, devA, false)                          // tombstones never take part
	out = append(out, mk("U3", "three-way duplicate; other gid / other text bytes / other scope are not duplicates; scope k dedups on its own",
		st(gs(g1), is(d1, d2, d3, other, title, sec1, sec2, dead)),
		st(gs(g1), is(d1, sys(2, t0+3001, false), sys(3, t0+2001, false), other, title, sec1, sys(7, t0+4001, true), dead)),
		is(sys(2, t0+3001, false), sys(3, t0+2001, false), sys(7, t0+4001, true))))
	return out
}

func gcState(gens []gcGen) State {
	s := st(nil, nil)
	for _, g := range gens {
		for i := 1; i <= g.Count; i++ {
			s.Items = append(s.Items, Item{ID: fmt.Sprintf(g.IDFormat, i), Rev: g.RevBase + int64(i)*g.RevStep, By: g.By, Del: true, Secret: g.Secret})
		}
	}
	return s
}

func (b builder) tombstoneGC() []gcVec {
	mk := func(id, name string, gens []gcGen, wantRemoved []string) gcVec {
		s := gcState(gens)
		got, removed := TrimTombstones(s, MaxTombstones)
		ids := []string{}
		for _, k := range removed {
			ids = append(ids, k[2:])
		}
		b.eq(id+" removed", ids, wantRemoved)
		b.eq(id+" normalize", Normalize(s), got)
		return gcVec{ID: id, Name: name, Max: MaxTombstones, Generate: gens, ExpectRemoved: ids, DigestsBefore: digests(s), DigestsAfter: digests(got)}
	}
	const f = "74%06x-0000-4000-8000-000000000000"
	const fk = "6b%06x-0000-4000-8000-000000000000"
	note := "record i = 1..count: item tombstone {id: sprintf(id_format, i) (i as 6 lowercase hex digits), rev: rev_base + i × rev_step, by, del: true, secret}"
	tiedIDs := make([]string, 501)
	for i := range tiedIDs {
		tiedIDs[i] = fmt.Sprintf(f, i+1)
	}
	vectors := []gcVec{
		mk("T1", "502 tombstones in scope c: the 2 with the smallest (rev, by, id) are removed; the 3 in scope k are untouched (limit is per scope)",
			[]gcGen{{502, f, t0, 1, devA, false, note}, {3, fk, t0, 1, devA, true, note}},
			[]string{fmt.Sprintf(f, 1), fmt.Sprintf(f, 2)}),
		mk("T2", "all 501 share rev: the floor removes every tombstone at that revision",
			[]gcGen{{501, f, t0 + 7, 0, devB, false, note}},
			tiedIDs),
		mk("T3", "exactly 500: nothing is removed",
			[]gcGen{{500, f, t0, 1, devA, false, note}}, []string{}),
	}
	live := item(1, t0, devA, GroupCommon, "", "older live item")
	promoted := live
	promoted.Rev, promoted.By = t0+2, SystemBy
	gens := []gcGen{{501, f, t0, 1, devA, false, note}}
	s := gcState(gens)
	s.Items = append(s.Items, live)
	want := gcState(gens)
	want.Items = append(want.Items[1:], promoted)
	want.FloorC = t0 + 1
	got, removed := TrimTombstones(s, MaxTombstones)
	b.eq("T4 state", got, want.sorted())
	b.eq("T4 removed", removed, []string{"i\t" + fmt.Sprintf(f, 1)})
	return append(vectors, gcVec{ID: "T4", Name: "floor advances past an older live item and promotes it with the system writer",
		Max: MaxTombstones, Generate: gens, ExpectRemoved: []string{fmt.Sprintf(f, 1)}, DigestsBefore: digests(s), DigestsAfter: digests(want),
		Live: is(live), ExpectLive: is(promoted), ExpectFloorC: want.FloorC})

}

func (b builder) gate(d *doc) {
	d.BulkGate.Formula = "L = local live items before the batch; D = local live items the batch would tombstone, prune via a floor, or evict via the cap. triggered = D > 5 AND 100·D > 25·L  (i.e. D > max(5, 25% of L))"
	for _, r := range []gateRow{
		{0, 0, false}, {4, 4, false}, {5, 5, false}, {6, 6, true}, {8, 5, false}, {8, 6, true},
		{20, 5, false}, {20, 6, true}, {23, 6, true}, {24, 6, false}, {24, 7, true},
		{40, 10, false}, {40, 11, true}, {41, 10, false}, {41, 11, true}, {44, 11, false}, {44, 12, true},
		{100, 6, false}, {100, 25, false}, {100, 26, true}, {400, 100, false}, {400, 101, true},
	} {
		b.eq(fmt.Sprintf("gate(%d,%d)", r.Live, r.Deletions), GateTriggered(r.Live, r.Deletions), r.Triggered)
		d.BulkGate.Table = append(d.BulkGate.Table, r)
	}
	now := t0 + 100000
	var local []Item
	for n := 1; n <= 8; n++ {
		local = append(local, item(n, t0+1000, devA, GroupCommon, "", fmt.Sprintf("pinned text %d", n)))
	}
	tombs := func(ns ...int) []Item {
		var out []Item
		for _, n := range ns {
			out = append(out, itomb(n, t0+5000, devB, false))
		}
		return out
	}
	edit := item(7, t0+6000, devB, GroupCommon, "edited", "pinned text 7 (edited on B)")
	fresh := item(9, t0+6000, devB, GroupCommon, "", "new on B")
	mk := func(id, name string, in []Item, wantL, wantD int, wantTrig bool, wantQ []Item, want []Item) gateScenario {
		res := ApplyBatch(st(nil, local), st(nil, in), now, true)
		b.eq(id+" L", res.Live, wantL)
		b.eq(id+" D", res.Deletions, wantD)
		b.eq(id+" triggered", res.Triggered, wantTrig)
		if wantQ == nil {
			wantQ = []Item{}
		}
		b.eq(id+" quarantined", res.Quarantined, wantQ)
		b.eq(id+" state", res.State, st(nil, want).sorted())
		b.eq(id+" drops", res.Drops, []Drop{})
		return gateScenario{id, name, now, true, st(nil, local), st(nil, in), res.Live, res.Deletions, res.Triggered, res.Quarantined, res.State}
	}
	six := tombs(1, 2, 3, 4, 5, 6)
	d.BulkGate.Scenarios = append(d.BulkGate.Scenarios, mk("B1",
		"L=8, D=6 > max(5, 2): gate fires — the 6 tombstones are quarantined, the edit and the new item in the same batch still apply",
		append(append([]Item{}, six...), edit, fresh), 8, 6, true, six,
		[]Item{local[0], local[1], local[2], local[3], local[4], local[5], edit, local[7], fresh}))
	five := tombs(1, 2, 3, 4, 5)
	d.BulkGate.Scenarios = append(d.BulkGate.Scenarios, mk("B2",
		"L=8, D=5 is not > 5: below threshold — the tombstones apply",
		append(append([]Item{}, five...), edit, fresh), 8, 5, false, nil,
		[]Item{five[0], five[1], five[2], five[3], five[4], local[5], edit, local[7], fresh}))
	stale := []Item{itomb(6, t0+500, devB, false), itomb(7, t0+500, devB, false)} // older than local: lose LWW
	d.BulkGate.Scenarios = append(d.BulkGate.Scenarios, mk("B3",
		"7 tombstones arrive but 2 lose LWW: only effective deletions count, D=5 → not triggered",
		append(append([]Item{}, five...), stale...), 8, 5, false, nil,
		[]Item{five[0], five[1], five[2], five[3], five[4], local[5], local[6], local[7]}))
	floorLocal := st(nil, append([]Item{}, local...))
	floorLocal.Items = append(floorLocal.Items, secret(10, t0+1000, devA, GroupSecret, "", "private"))
	floors := st(nil, is(edit, fresh))
	floors.FloorC, floors.FloorK = t0+4000, t0+4000
	quarantined := []Item{}
	for _, it := range floorLocal.Items {
		if it.ID != edit.ID {
			quarantined = append(quarantined, Tombstone(it, t0+4000, SystemBy))
		}
	}
	want := floorLocal.sorted()
	want.Items[6] = edit
	want.Items = append(want.Items, fresh)
	res := ApplyBatch(floorLocal, floors, now, true)
	b.eq("B4 L/D/triggered", []any{res.Live, res.Deletions, res.Triggered}, []any{9, 8, true})
	b.eq("B4 quarantined", res.Quarantined, quarantined)
	b.eq("B4 state", res.State, want.sorted())
	d.BulkGate.Scenarios = append(d.BulkGate.Scenarios, gateScenario{"B4", "common and secret floors cause 8 deletions; roll back both floors and quarantine synthetic tombstones", now, true, floorLocal, floors, 9, 8, true, quarantined, want.sorted()})
}

func (b builder) wire(d *doc) {
	s := withTombstones()
	msg := func(id, name, typ string, v any) (wireMsg, []byte) {
		body := Encode(v)
		inner, header, err := v3proto.BuildInner("pin", "", body, 0)
		if err != nil {
			b.t.Fatal(err)
		}
		if len(body) > MaxMsgBytes {
			b.t.Fatalf("%s: body over PIN_MAX_MSG_BYTES", id)
		}
		return wireMsg{id, name, typ, string(body), len(body), string(header), len(inner), Bucket(len(inner))}, body
	}
	w1, digestBody := msg("W1", "digest of fixture D5/D6 with scope k enabled", "digest", NewDigestMsg(s, true))
	w2, _ := msg("W2", "digest of the same replica with scope k not enabled: `sc` has no `k` member", "digest", NewDigestMsg(s, false))
	w3, _ := msg("W3", "index of scope c (floor and tuples [id, rev, by, del 0|1, ch], sorted by id)", "index", NewIndexMsg(s, ScopeCommon))
	w4, _ := msg("W4", "index of scope k: `g` is always empty", "index", NewIndexMsg(s, ScopeSecret))
	w5, _ := msg("W5", "delta: one group, one live item, one tombstone, plus `want`", "delta",
		NewDeltaMsg(gs(s.Groups[0]), is(s.Items[0], s.Items[4]), Want{G: []string{gid(2)}, I: []string{iid(2)}}, false))
	floorState := st(nil, nil)
	floorState.FloorC, floorState.FloorK = t0, t0+1
	w6, _ := msg("W6", "common index advertises a nonzero floor with no records", "index", NewIndexMsg(floorState, ScopeCommon))
	w7, _ := msg("W7", "directed delta carrying common and secret floors", "delta", NewDeltaMsgWithFloor(nil, nil, Want{}, false, floorState.FloorC, floorState.FloorK, true))
	b.eq("W6 floor", w6.Body, fmt.Sprintf(`{"v":2,"t":"index","s":"c","g":[],"i":[],"f":%d}`, t0))
	b.eq("W7 floors", w7.Body, fmt.Sprintf(`{"v":2,"t":"delta","g":[],"i":[],"want":{"g":[],"i":[]},"more":false,"fc":%d,"fk":%d}`, t0, t0+1))
	b.eq("W7 secret floor disabled", NewDeltaMsgWithFloor(nil, nil, Want{}, false, t0, t0+1, false).Fk, int64(0))
	d.Wire.Messages = []wireMsg{w1, w2, w3, w4, w5, w6, w7}
	b.eq("W1 bucket", w1.Bucket, 256)
	b.eq("W3 bucket", w3.Bucket, 1024)

	// W1 carried in a real v3 envelope with the §14 inputs (content key = K2).
	const room = "00112233445566778899aabbccddeeff"
	keys, err := v3proto.DeriveGroupKeys(room, seq(0x00, 0x1f), 1)
	if err != nil {
		b.t.Fatal(err)
	}
	b.eq("content key = K2", hex.EncodeToString(keys.Content), "d7205a81b1990043b51e7e26cdf20d41a5f1469c5628675a77e0c7b433e47e67")
	seal := func(id, name, target string, seqNo uint64, nonce []byte) wireEnvelope {
		inner, header, err := v3proto.BuildInner("pin", "", digestBody, w1.Bucket)
		if err != nil {
			b.t.Fatal(err)
		}
		e := v3proto.Envelope{V: 3, Kind: "e2ee", Alg: "A256GCM", RoomID: room, KeyEpoch: 1, SenderDeviceID: devA,
			InstanceID: v3proto.B64u(seq(0xb0, 0xb7)), Seq: seqNo, Ts: t0 / 1000, MetaKind: "text", Ephemeral: true, TTLSeconds: 60,
			TargetDeviceID: target}
		if err := e.Seal(keys.Content, nonce, inner); err != nil {
			b.t.Fatal(err)
		}
		if err := e.Validate(); err != nil {
			b.t.Fatalf("%s: relay-side envelope validation: %v", id, err)
		}
		full := e.Marshal()
		sum := sha256.Sum256(inner)
		// round trip
		back, err := e.Open(keys.Content)
		if err != nil || !bytes.Equal(back, inner) {
			b.t.Fatalf("%s: round trip", id)
		}
		return wireEnvelope{id, name, "W1", hex.EncodeToString(keys.Content), string(e.AAD()), string(header),
			hex.EncodeToString(sum[:]), len(inner), e.Nonce, e.Ciphertext, string(full)}
	}
	d.Wire.Envelope = []wireEnvelope{
		seal("E1", "broadcast: meta_kind text, ephemeral true, ttl_seconds 60, inner kind \"pin\" zero-padded to the 256-byte bucket", "", 45, seq(0x60, 0x6b)),
		seal("E2", "the same message targeted to device B (target_device_id is bound by the AAD)", devB, 46, seq(0x70, 0x7b)),
	}
}

func (b builder) pcvault(d *doc) {
	// U+00E9 precomposed; the NFD input spells it "e" + U+0301.
	const password = "PolaClip 测试 caf\u00e9 2026"
	const passwordNFD = "PolaClip 测试 cafe\u0301 2026"
	salt, nonce := seq(0xa0, 0xaf), seq(0xb0, 0xbb)
	s := populated()
	plain := Encode(VaultPlain{V: 1, ExportedAt: t0 + 86400000, Sc: []string{ScopeCommon, ScopeSecret}, G: s.Groups, I: s.Items})
	f := SealVault([]byte(password), salt, nonce, plain, VaultIter)
	file := Encode(f)
	key := PBKDF2SHA256([]byte(password), salt, VaultIter, 32)

	got, err := OpenVault(file, []byte(password))
	if err != nil || !bytes.Equal(got, plain) {
		b.t.Fatalf("pcvault round trip: %v", err)
	}
	var back VaultPlain
	if json.Unmarshal(got, &back) != nil || len(back.G) != 1 || len(back.I) != 4 {
		b.t.Fatal("pcvault plaintext shape")
	}
	psum, fsum := sha256.Sum256(plain), sha256.Sum256(file)
	v := vaultVec{Password: password, PasswordNFD: passwordNFD, PasswordHex: hex.EncodeToString([]byte(password)),
		SaltHex: hex.EncodeToString(salt), NonceHex: hex.EncodeToString(nonce), Iter: VaultIter, KeyHex: hex.EncodeToString(key),
		AAD: VaultAAD, Plaintext: string(plain), PlaintextSHA: hex.EncodeToString(psum[:]),
		File: string(file), FileSHA: hex.EncodeToString(fsum[:])}

	// PBKDF2 primitive: two published low-iteration vectors + the file key.
	kdf := func(id string, pw, sl []byte, iter int, want, note string) {
		dk := hex.EncodeToString(PBKDF2SHA256(pw, sl, iter, 32))
		if want != "" {
			b.eq(id, dk, want)
		}
		v.KDF = append(v.KDF, kdfVec{id, hex.EncodeToString(pw), hex.EncodeToString(sl), iter, 32, dk, note})
	}
	kdf("V1", []byte("password"), []byte("salt"), 1, "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b",
		"low-iteration primitive check only (password \"password\", salt \"salt\"); a .pcvault reader MUST reject iterations < 600000")
	kdf("V2", []byte("password"), []byte("salt"), 4096, "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a",
		"low-iteration primitive check only; fast enough for every unit-test run")
	kdf("V3", []byte(password), salt, VaultIter, v.KeyHex, "the exact 600000-iteration key of the file vector below")
	// 64-byte output crosses the 32-byte block boundary (RFC 7914 §11 vector).
	if got := hex.EncodeToString(PBKDF2SHA256([]byte("passwd"), []byte("salt"), 1, 64)); got !=
		"55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783" {
		b.t.Fatalf("PBKDF2 RFC 7914 vector: %s", got)
	}

	neg := func(id, desc, pw string, file []byte, want string, wantErr error) {
		if _, err := OpenVault(file, []byte(pw)); err != wantErr {
			b.t.Fatalf("%s: got %v want %v", id, err, wantErr)
		}
		v.Negative = append(v.Negative, vaultNeg{id, desc, pw, string(file), want})
	}
	mut := func(fn func(*VaultFile)) []byte { c := f; fn(&c); return Encode(c) }
	neg("N1", "wrong passphrase", "PolaClip 测试 cafe 2026", file, "auth_fail", ErrVaultAuth)
	neg("N2", "NFD passphrase bytes used without NFC normalization", passwordNFD, file, "auth_fail", ErrVaultAuth)
	neg("N3", "payload: first ciphertext byte flipped", password, mut(func(c *VaultFile) {
		ct, _ := decB64u(c.Payload, -1)
		ct[0] ^= 1
		c.Payload = B64u(ct)
	}), "auth_fail", ErrVaultAuth)
	neg("N4", "iterations raised to 600001 (the derived key changes)", password, mut(func(c *VaultFile) { c.Iterations = VaultIter + 1 }), "auth_fail", ErrVaultAuth)
	neg("N5", "iterations lowered to 4096: rejected before any key derivation", password, mut(func(c *VaultFile) { c.Iterations = 4096 }), "format_reject", ErrVaultFormat)
	neg("N6", "v = 2", password, mut(func(c *VaultFile) { c.V = 2 }), "format_reject", ErrVaultFormat)
	neg("N7", "unknown top-level field", password, append(append([]byte{}, file[:len(file)-1]...), []byte(`,"hint":"x"}`)...), "format_reject", ErrVaultFormat)
	neg("N8", "salt with base64 padding", password, mut(func(c *VaultFile) { c.Salt += "==" }), "format_reject", ErrVaultFormat)
	legacy := map[string]any{"format": f.Format, "v": 1, "kdf": "PBKDF2-HMAC-SHA256", "iter": f.Iterations, "salt": f.Salt, "nonce": f.Nonce, "ciphertext": f.Payload}
	neg("N9", "other member names (iter / ciphertext) and kdf label: not a v1 file", password, Encode(legacy), "format_reject", ErrVaultFormat)
	neg("N10", "iterations raised to 2000001: rejected before key derivation", password, mut(func(c *VaultFile) { c.Iterations = VaultMaxIter + 1 }), "format_reject", ErrVaultFormat)
	v.NegativeNotes = "auth_fail = AES-256-GCM authentication fails (indistinguishable from a wrong passphrase); format_reject = refused by the §18.13 reader rules before decryption. N2 holds because the reader must NFC-normalize: feeding password_nfd_input through NFC yields password, which opens the file."
	d.PCVault = v
}

func build(t *testing.T) []byte {
	b := builder{t}
	var d doc
	d.Schema, d.Protocol, d.PinSync = "polaclip-pinsync-vectors/1", 3, Version
	d.Spec = "PROTOCOL_V3.md §18 (PinSync v2)"
	d.Generator = "relay/internal/pinsync (Go stdlib): go test ./internal/pinsync -run TestVectors -update"
	d.Notes = []string{
		"Byte-exact across platforms: digest lines / canonical / h, every expect state, drops, quarantined, effective_gid, pcvault key / aad / file, wire envelopes (aad, ciphertext).",
		"NOT byte-exact: the member order and whitespace of PinSync message bodies and of record objects. wire.messages[].body is the reference encoder's output; receivers parse JSON, they never compare bodies.",
		"State = {g: [Group], i: [Item], fc?: integer, fk?: integer}; arrays are sorted by id; omitted floors are zero.",
		"drops[] contains diagnostics {type, id, reason}; a floor diagnostic has type f and its scope as id. Limit drops are in ascending ID order within each record type.",
		"rev, cat, exported_at and now_ms are Unix milliseconds. ids: 67…… = groups ('g'), 69…… = items ('i').",
		"Crypto outputs use the Go reference implementation. The v3 K2 content key is checked against the protocol vector.",
	}
	d.Constants = constants{MaxItems, MaxGroups, MaxTombstones, MaxItemTextBytes, MaxTitleBytes, MaxGroupNameBytes, MaxSrcBytes,
		MaxMsgBytes, MaxBatchMessages, FutureSkewMs, SystemBy, TextBuckets, 12, 120, GateMinDeletes, GatePercent, 60, VaultIter, VaultMaxIter, VaultMinPassphraseLen, VaultMaxFileBytes, VaultAAD}
	d.Devices.A, d.Devices.B, d.Devices.C, d.Devices.System = devA, devB, devC, SystemBy
	d.Devices.Note = "bytewise order: system < A < B < C"
	d.Digest = b.digest()
	d.Merge = b.merge()
	d.Orphan = b.orphan()
	d.ScopeMove = b.scopeMove()
	d.Dedup = b.dedup()
	d.TombstoneGC = b.tombstoneGC()
	b.gate(&d)
	b.wire(&d)
	b.pcvault(&d)
	d.PeerK = trackerVectors(t, "peer_k")
	d.Mismatch = trackerVectors(t, "mismatch")
	d.Inflight = trackerVectors(t, "inflight")
	d.LimitSuppress = trackerVectors(t, "limit_suppress")

	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	if err := enc.Encode(d); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func trackerVectors(t *testing.T, kind string) []trackerVec {
	base := func(id, name string, s ...trackerStep) trackerVec { return trackerVec{id, name, s} }
	var out []trackerVec
	switch kind {
	case "peer_k":
		out = []trackerVec{base("PK1", "roster and epoch", trackerStep{Op: "epoch", Epoch: 7}, trackerStep{Op: "set", Peer: devA, HasK: true, Epoch: 7, Want: true}, trackerStep{Op: "send", Peer: devA, Epoch: 7, Want: true}, trackerStep{Op: "set", Peer: devB, HasK: true, Epoch: 7, Want: false}, trackerStep{Op: "send", Peer: devA, Epoch: 6, Want: false}, trackerStep{Op: "roster", Peer: devA, Want: false}, trackerStep{Op: "send", Peer: devA, Epoch: 7, Want: false}), base("PK2", "epoch change", trackerStep{Op: "epoch", Epoch: 8}, trackerStep{Op: "set", Peer: devA, HasK: true, Epoch: 8, Want: true}, trackerStep{Op: "epoch", Epoch: 9}, trackerStep{Op: "send", Peer: devA, Epoch: 8, Want: false})}
	case "mismatch":
		out = []trackerVec{base("MM1", "window and clear", trackerStep{Op: "record", Peer: devA, Typ: "i", ID: iid(1), CH: "x", Now: t0}, trackerStep{Op: "check", Peer: devA, Typ: "i", ID: iid(1), CH: "x", Now: t0 + 599999, Want: true}, trackerStep{Op: "check", Peer: devA, Typ: "i", ID: iid(1), CH: "y", Now: t0 + 1, Want: false}, trackerStep{Op: "check", Peer: devA, Typ: "i", ID: iid(1), CH: "x", Now: t0 + 600000, Want: false}, trackerStep{Op: "clear", Want: false}, trackerStep{Op: "check", Peer: devA, Typ: "i", ID: iid(1), CH: "x", Now: t0 + 2, Want: false})}
	case "inflight":
		out = []trackerVec{base("IF1", "reserve and release", trackerStep{Op: "reserve", Peer: devA, Typ: "i", ID: iid(1), Now: t0, Want: true}, trackerStep{Op: "elsewhere", Peer: devB, Typ: "i", ID: iid(1), Now: t0 + 1, Want: true}, trackerStep{Op: "reserve", Peer: devB, Typ: "i", ID: iid(1), Now: t0 + 1, Want: false}, trackerStep{Op: "clear_record", Typ: "i", ID: iid(1), Want: false}, trackerStep{Op: "reserve", Peer: devB, Typ: "i", ID: iid(1), Now: t0 + 2, Want: true}, trackerStep{Op: "clear_peer", Peer: devB, Want: false}, trackerStep{Op: "reserve", Peer: devA, Typ: "i", ID: iid(1), Now: t0 + 3, Want: true}, trackerStep{Op: "elsewhere", Peer: devB, Typ: "i", ID: iid(1), Now: t0 + 30000, Want: false}, trackerStep{Op: "clear_all", Want: false})}
	case "limit_suppress":
		out = []trackerVec{base("LS1", "capacity suppression", trackerStep{Op: "record", Peer: devA, Digest: "d1", Typ: "i", ID: iid(1), Rev: 2, By: "b", CH: "c"}, trackerStep{Op: "check", Peer: devA, Digest: "d1", Typ: "i", ID: iid(1), Rev: 2, By: "b", CH: "c", LocalLive: 5, MaxCap: 5, Want: true}, trackerStep{Op: "check", Peer: devA, Digest: "d1", Typ: "i", ID: iid(1), Rev: 2, By: "b", CH: "c", LocalLive: 4, MaxCap: 5, Want: false}, trackerStep{Op: "record", Peer: devA, Digest: "d1", Typ: "i", ID: iid(1), Rev: 2, By: "b", CH: "c"}, trackerStep{Op: "digest", Peer: devA, Digest: "d2"}, trackerStep{Op: "check", Peer: devA, Digest: "d1", Typ: "i", ID: iid(1), Rev: 2, By: "b", CH: "c", LocalLive: 5, MaxCap: 5, Want: false}, trackerStep{Op: "record", Peer: devA, Digest: "d1", Typ: "i", ID: iid(1), Rev: 2, By: "b", CH: "c"}, trackerStep{Op: "check", Peer: devA, Digest: "d1", Typ: "i", ID: iid(1), Rev: 3, By: "b", CH: "c", LocalLive: 5, MaxCap: 5, Want: false})}
	}
	for vi := range out {
		runTracker(t, kind, &out[vi])
	}
	return out
}

func runTracker(t *testing.T, kind string, v *trackerVec) {
	roster := map[string]bool{devA: true}
	pk := PeerKTable{}
	mm := MismatchTable{}
	inf := InflightWantTable{}
	ls := LimitRejectTable{}
	for i := range v.Steps {
		s := &v.Steps[i]
		var got bool
		switch kind {
		case "peer_k":
			switch s.Op {
			case "epoch":
				pk.OnEpochChange(s.Epoch)
			case "set":
				pk.Set(s.Peer, s.HasK, s.Epoch, roster)
				got = pk.peers[s.Peer] == s.Epoch
			case "send":
				got = pk.CanSendSecret(s.Peer, s.Epoch, roster)
			case "roster":
				delete(roster, s.Peer)
				pk.OnRosterChange(roster)
			}
		case "mismatch":
			switch s.Op {
			case "record":
				mm.Record(s.Peer, s.Typ, s.ID, s.CH, s.Now)
			case "check":
				got = mm.IsSuppressed(s.Peer, s.Typ, s.ID, s.CH, s.Now)
			case "clear":
				mm.ClearEpoch()
			}
		case "inflight":
			switch s.Op {
			case "reserve":
				got = inf.Reserve(s.Peer, s.Typ, s.ID, s.Now)
			case "elsewhere":
				got = inf.IsWantedElsewhere(s.Peer, s.Typ, s.ID, s.Now)
			case "clear_record":
				inf.ClearRecord(s.Typ, s.ID)
			case "clear_peer":
				inf.ClearPeer(s.Peer)
			case "clear_all":
				inf.ClearAll()
			}
		case "limit_suppress":
			switch s.Op {
			case "record":
				ls.Record(s.Peer, s.Digest, s.Typ, s.ID, s.Rev, s.By, s.CH)
			case "check":
				got = ls.IsSuppressed(s.Peer, s.Digest, s.Typ, s.ID, s.Rev, s.By, s.CH, s.LocalLive, s.MaxCap)
			case "digest":
				ls.OnPeerDigest(s.Peer, s.Digest)
			}
		}
		if s.Op == "set" {
			got = pk.peers[s.Peer] == s.Epoch
		}
		if strings.Contains(s.Op, "clear") || s.Op == "epoch" || s.Op == "roster" || s.Op == "record" || s.Op == "digest" {
			got = false
		}
		s.Want = got
	}
}

// TestVectors rebuilds every vector from the reference implementation (each
// case also asserts a hand-written expectation) and requires the result to be
// byte-identical to spec/pin-sync-vectors.json.
func TestVectors(t *testing.T) {
	got := build(t)
	if *update {
		if err := os.WriteFile(vectorsPath, got, 0o644); err != nil {
			t.Fatal(err)
		}
		t.Logf("wrote %s (%d bytes)", vectorsPath, len(got))
		return
	}
	want, err := os.ReadFile(vectorsPath)
	if err != nil {
		t.Fatalf("%v (run with -update to generate)", err)
	}
	if !bytes.Equal(got, want) {
		t.Fatalf("%s is stale: regenerate with `go test ./internal/pinsync -run TestVectors -update` and review the diff", vectorsPath)
	}
}

// TestVectorsFile replays the committed JSON the way a platform client does:
// it reads inputs from the file and checks the outputs, without the builder.
func TestVectorsFile(t *testing.T) {
	raw, err := os.ReadFile(vectorsPath)
	if err != nil {
		t.Fatal(err)
	}
	var d doc
	if err := json.Unmarshal(raw, &d); err != nil {
		t.Fatal(err)
	}
	b := builder{t}
	n := 0
	for _, v := range d.Digest {
		sum := sha256.Sum256([]byte(v.Canonical))
		b.eq(v.ID+" canonical hash", B64u(sum[:]), v.H)
		b.eq(v.ID+" SHA256 hex", hex.EncodeToString(sum[:]), v.SHA256Hex)
		lines := append([]string{}, DigestLines(v.State, v.Scope)...)
		b.eq(v.ID+" lines", lines, v.Lines)
		b.eq(v.ID+" canonical", Canonical(lines), v.Canonical)
		gn, gh := Digest(v.State, v.Scope)
		b.eq(v.ID, []any{gn, gh}, []any{v.N, v.H})
		n++
	}
	for _, v := range d.Merge {
		got, drops := Merge(v.Local, v.Incoming, v.NowMs, v.KEnabled)
		b.eq(v.ID, got, v.Expect)
		b.eq(v.ID+" drops", drops, v.Drops)
		if v.ID == "M16" || v.ID == "M17" {
			reverse, _ := Merge(v.Incoming, v.Local, v.NowMs, v.KEnabled)
			b.eq(v.ID+" reverse", reverse, v.Expect)
		}
		n++
	}
	for _, v := range d.Orphan {
		cur := v.Local
		for _, s := range v.Steps {
			cur, _ = Merge(cur, s.Incoming, v.NowMs, v.KEnabled)
			b.eq(v.ID+" state", cur, s.Expect)
			b.eq(v.ID+" effective", effectiveOf(cur), s.Effective)
			b.eq(v.ID+" digests", digests(cur), s.Digests)
		}
		n++
	}
	for _, v := range d.ScopeMove {
		var old Item
		for _, it := range v.Before.Items {
			if it.ID == v.OldID {
				old = it
			}
		}
		tombstone, created := MoveScope(old, v.NewID, v.ToGid, v.ToSecret, v.NowMs, v.Self)
		b.eq(v.ID+" tombstone", tombstone, v.ExpectTombstone)
		b.eq(v.ID+" created", created, v.ExpectCreated)
		after, _ := Merge(v.Before, st(nil, is(tombstone, created)), v.NowMs, true)
		b.eq(v.ID+" after", after, v.After)
		b.eq(v.ID+" digests", digests(after), v.DigestsAfter)
		n++
	}
	for _, v := range d.Dedup {
		got, synth := Dedup(v.State)
		b.eq(v.ID, got, v.Expect)
		b.eq(v.ID+" synthesized", synth, v.Synthesized)
		n++
	}
	for _, v := range d.TombstoneGC {
		s := gcState(v.Generate)
		s.Items = append(s.Items, v.Live...)
		b.eq(v.ID+" before", digests(s), v.DigestsBefore)
		after, removed := TrimTombstones(s, v.Max)
		ids := []string{}
		for _, key := range removed {
			ids = append(ids, key[2:])
		}
		b.eq(v.ID+" removed", ids, v.ExpectRemoved)
		b.eq(v.ID+" after", digests(after), v.DigestsAfter)
		if len(v.ExpectLive) > 0 {
			live := []Item{}
			for _, it := range after.Items {
				if !it.Del {
					live = append(live, it)
				}
			}
			b.eq(v.ID+" live", live, v.ExpectLive)
			b.eq(v.ID+" floor", after.FloorC, v.ExpectFloorC)
		}
		n++
	}
	for _, r := range d.BulkGate.Table {
		b.eq(fmt.Sprintf("gate(%d,%d)", r.Live, r.Deletions), GateTriggered(r.Live, r.Deletions), r.Triggered)
		n++
	}
	for _, v := range d.BulkGate.Scenarios {
		res := ApplyBatch(v.Local, v.Incoming, v.NowMs, v.KEnabled)
		b.eq(v.ID, res.State, v.Expect)
		b.eq(v.ID+" L/D", []int{res.Live, res.Deletions}, []int{v.Live, v.Deletions})
		b.eq(v.ID+" quarantined", res.Quarantined, v.Quarantined)
		b.eq(v.ID+" triggered", res.Triggered, v.Triggered)
		n++
	}
	for _, v := range d.Wire.Messages {
		version, typ, ok := ParseWireVersion([]byte(v.Body))
		b.eq(v.ID+" compatible wire header", ok, true)
		b.eq(v.ID+" wire version", version, 2)
		b.eq(v.ID+" wire type", typ, v.Type)
		n++
	}
	for _, v := range d.Wire.Envelope {
		var e v3proto.Envelope
		if err := json.Unmarshal([]byte(v.EnvelopeJSON), &e); err != nil {
			t.Fatal(err)
		}
		key, _ := hex.DecodeString(v.ContentKeyHex)
		b.eq(v.ID+" aad", string(e.AAD()), v.AAD)
		inner, err := e.Open(key)
		if err != nil {
			t.Fatalf("%s: open: %v", v.ID, err)
		}
		hl := int(inner[0])<<24 | int(inner[1])<<16 | int(inner[2])<<8 | int(inner[3])
		b.eq(v.ID+" header", string(inner[4:4+hl]), v.HeaderJSON)
		var h v3proto.InnerHeader
		if err := json.Unmarshal(inner[4:4+hl], &h); err != nil || h.Kind != "pin" || h.Mime != "" {
			t.Fatalf("%s: inner header %s", v.ID, inner[4:4+hl])
		}
		body := inner[4+hl : 4+hl+h.Len]
		for _, m := range d.Wire.Messages {
			if m.ID == v.Message {
				b.eq(v.ID+" body", string(body), m.Body)
			}
		}
		for _, z := range inner[4+hl+h.Len:] {
			if z != 0 {
				t.Fatalf("%s: non-zero padding", v.ID)
			}
		}
		b.eq(v.ID+" inner len", len(inner), v.InnerLen)
		n++
	}
	pt, err := OpenVault([]byte(d.PCVault.File), []byte(d.PCVault.Password))
	if err != nil {
		t.Fatalf("pcvault: %v", err)
	}
	b.eq("pcvault plaintext", string(pt), d.PCVault.Plaintext)
	n++
	for _, v := range d.PCVault.Negative {
		want := ErrVaultFormat
		if v.Expect == "auth_fail" {
			want = ErrVaultAuth
		}
		_, err := OpenVault([]byte(v.File), []byte(v.Password))
		b.eq(v.ID, err, want)
		n++
	}
	for kind, vv := range map[string][]trackerVec{"peer_k": d.PeerK, "mismatch": d.Mismatch, "inflight": d.Inflight, "limit_suppress": d.LimitSuppress} {
		for _, v := range vv {
			want := append([]trackerStep(nil), v.Steps...)
			got := v
			runTracker(t, kind, &got)
			for i := range want {
				b.eq(v.ID+fmt.Sprintf(" step %d", i), got.Steps[i].Want, want[i].Want)
				n++
			}
		}
	}
	t.Logf("spec/pin-sync-vectors.json: %d cases replayed", n)
}

func TestApplyBatchQuarantinesFloorDeletes(t *testing.T) {
	local := st(nil, nil)
	local.FloorC = t0 - 1
	for n := 1; n <= 6; n++ {
		local.Items = append(local.Items, item(n, t0, devA, GroupCommon, "", fmt.Sprintf("common-%d", n)))
	}
	private := secret(7, t0+3, devA, GroupSecret, "", "private")
	local.Items = append(local.Items, private)
	in := st(nil, nil)
	in.FloorC, in.FloorK = t0+1, t0+2
	result := ApplyBatch(local, in, t0+10, true)
	b := builder{t}
	b.eq("triggered", result.Triggered, true)
	b.eq("counts", []int{result.Live, result.Deletions}, []int{7, 6})
	quarantined := []Item{}
	for _, it := range local.Items[:6] {
		quarantined = append(quarantined, Tombstone(it, in.FloorC, SystemBy))
	}
	b.eq("quarantined", result.Quarantined, quarantined)
	want := local
	want.FloorK = in.FloorK
	b.eq("state with only destructive floor rolled back", result.State, want)

	explicit := in
	for _, it := range local.Items[:6] {
		explicit.Items = append(explicit.Items, Tombstone(it, in.FloorC+1, devB))
	}
	result = ApplyBatch(local, explicit, t0+10, true)
	b.eq("explicit tombstones and overlapping floor trigger", result.Triggered, true)
	b.eq("explicit tombstones quarantined once", result.Quarantined, explicit.Items)
	b.eq("overlapping floor rolled back", result.State, want)

	local.Items = local.Items[5:]
	result = ApplyBatch(local, in, t0+10, true)
	b.eq("single deletion does not trigger", result.Triggered, false)
	b.eq("single deletion count", result.Deletions, 1)
	b.eq("floor accepted", result.State, State{Groups: []Group{}, Items: is(private), FloorC: in.FloorC, FloorK: in.FloorK})
}

func TestPinSyncV2SkipsIncompatiblePeerVersion(t *testing.T) {
	for _, typ := range []string{"digest", "index", "delta"} {
		for _, v := range []int{1, 2, 3} {
			raw := []byte(fmt.Sprintf(`{"v":%d,"t":%q}`, v, typ))
			got, gotType, ok := ParseWireVersion(raw)
			if got != v || gotType != typ || ok != (v == 2) {
				t.Errorf("ParseWireVersion(%s) = (%d, %q, %t)", raw, got, gotType, ok)
			}
		}
	}
}

func TestCapRankTieBreaks(t *testing.T) {
	ranks := []capRank{
		{"a", 1, "b", "b"},
		{"b", 1, "b", "b"},
		{"c", 1, "b", "a"},
		{"d", 1, "a", "z"},
		{"e", 0, "z", "z"},
	}
	b := builder{t}
	for limit, want := range [][]string{{"a", "b", "c", "d", "e"}, {"a", "c", "d", "e"}, {"c", "d", "e"}, {"d", "e"}, {"e"}} {
		b.eq(fmt.Sprintf("cap %d", limit), capEvictions(ranks, limit, nil), want)
	}
}

func TestApplyBatchQuarantinesCapDisplacement(t *testing.T) {
	local, incoming := st(nil, nil), st(nil, nil)
	for n := 1; n <= MaxItems; n++ {
		local.Items = append(local.Items, item(n, t0, devA, GroupCommon, "", fmt.Sprintf("local %d", n)))
		incoming.Items = append(incoming.Items, item(n+MaxItems, t0+1, devB, GroupCommon, "", fmt.Sprintf("incoming %d", n)))
	}
	res := ApplyBatch(local, incoming, t0+1, true)
	b := builder{t}
	b.eq("gate", res.Triggered, false)
	b.eq("counts", []int{res.Live, res.Deletions}, []int{MaxItems, 0})
	b.eq("all local live items preserved", res.State, local)
	b.eq("no tombstones synthesized for cap eviction", res.Quarantined, []Item{})

	local.Items = local.Items[:MaxItems-2]
	res = ApplyBatch(local, incoming, t0+1, true)
	b.eq("gate with spare capacity", res.Triggered, false)
	b.eq("only two fresh records admitted", len(res.State.Items), MaxItems)
	b.eq("original records still present", res.State.Items[:MaxItems-2], local.Items)
}

func TestApplyBatchWindowedCumulativeGate(t *testing.T) {
	local := st(nil, nil)
	for n := 1; n <= 20; n++ {
		local.Items = append(local.Items, item(n, t0-1, devA, GroupCommon, "", fmt.Sprintf("text %d", n)))
	}
	batch := func(first int) State {
		s := st(nil, nil)
		for n := first; n < first+3; n++ {
			s.Items = append(s.Items, itomb(n, t0, devB, false))
		}
		return s
	}
	b := builder{t}
	res, prior := ApplyBatchWindowed(local, batch(1), t0, true, nil)
	b.eq("first batch accepted", res.Triggered, false)
	b.eq("first batch deletions", res.Deletions, 3)
	b.eq("events", prior, []DeletionEvent{{t0, iid(1)}, {t0, iid(2)}, {t0, iid(3)}})

	// At the inclusive boundary, 6 deletions out of the original 20 fire
	// the gate even though neither batch does so by itself.
	next, unchanged := ApplyBatchWindowed(res.State, batch(4), t0+BulkGateWindowMs, true, prior)
	b.eq("second batch quarantined", next.Triggered, true)
	b.eq("batch counts", []int{next.Live, next.Deletions}, []int{17, 3})
	b.eq("held tombstones", next.Quarantined, batch(4).Items)
	b.eq("state protected", next.State, res.State)
	b.eq("window unchanged", unchanged, prior)

	expiry := t0 + BulkGateWindowMs + 1
	expired, fresh := ApplyBatchWindowed(res.State, batch(4), expiry, true, prior)
	b.eq("old events expired", expired.Triggered, false)
	b.eq("only new events remain", fresh, []DeletionEvent{{expiry, iid(4)}, {expiry, iid(5)}, {expiry, iid(6)}})

	duplicateAndLive := []DeletionEvent{{t0, iid(1)}, {t0, iid(1)}, {t0, iid(2)}, {t0, iid(10)}}
	allowed, _ := ApplyBatchWindowed(res.State, batch(4), t0+1, true, duplicateAndLive)
	b.eq("duplicates and live-again IDs do not raise the count", allowed.Triggered, false)
	empty, _ := ApplyBatchWindowed(res.State, st(nil, nil), t0+1, true,
		append(prior, DeletionEvent{t0, iid(21)}, DeletionEvent{t0, iid(22)}, DeletionEvent{t0, iid(23)}))
	b.eq("an empty batch never triggers", empty.Triggered, false)
	b.eq("future events outside skew pruned", PruneDeletionWindow(
		[]DeletionEvent{{t0 + FutureSkewMs, iid(1)}, {t0 + FutureSkewMs + 1, iid(2)}}, t0),
		[]DeletionEvent{{t0 + FutureSkewMs, iid(1)}})
}

func TestValidFloor(t *testing.T) {
	for _, f := range []int64{-1, t0 + FutureSkewMs + 1, MaxRev + 1} {
		if ValidFloor(f, t0) {
			t.Errorf("accepted invalid floor %d", f)
		}
	}
	if ValidFloor(MaxRev+1, MaxRev) || !ValidFloor(0, t0) || !ValidFloor(t0+FutureSkewMs, t0) {
		t.Fatal("incorrect floor boundary")
	}
}
