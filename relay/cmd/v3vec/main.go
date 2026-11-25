// v3vec generates and verifies the PolaClip Sync Protocol v3 test vectors
// (PROTOCOL_V3.md §14, DRAFT v3.0-rc3) using only the Go standard library.
//
//	go run ./cmd/v3vec                       # print every vector + run self-checks
//	go run ./cmd/v3vec -check ../PROTOCOL_V3.md  # also compare against the spec text
//
// Every construction below is written from the spec text, not from any client
// implementation. Self-checks cover: HKDF against RFC 5869 A.1, AEAD round
// trips, AAD tamper failures, ECDH symmetry, inner binary framing round trip,
// size budget, reverse-proxy path invariance, pairing negative cases, the
// single-owner kick/rekey invariants (rc3 N1), the LAN/invite slot-token and
// separate commit quotas (N2), the 3-attempt SAS matcher (N3) and the relay
// profile limits (D8).
package main

import (
	"bufio"
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"net/url"
	"os"
	"strconv"
	"strings"
)

// ---------- primitives ----------

func b64u(b []byte) string { return base64.RawURLEncoding.EncodeToString(b) }
func hx(b []byte) string   { return hex.EncodeToString(b) }
func sha(b []byte) []byte  { s := sha256.Sum256(b); return s[:] }

func mac(key []byte, parts ...[]byte) []byte {
	m := hmac.New(sha256.New, key)
	for _, p := range parts {
		m.Write(p)
	}
	return m.Sum(nil)
}

func hkdfExtract(salt, ikm []byte) []byte { return mac(salt, ikm) }

func hkdfExpand(prk, info []byte, l int) []byte {
	var out, t []byte
	for c := byte(1); len(out) < l; c++ {
		t = mac(prk, t, info, []byte{c})
		out = append(out, t...)
	}
	return out[:l]
}

func u32be(x uint32) []byte { b := make([]byte, 4); binary.BigEndian.PutUint32(b, x); return b }

func lp(x []byte) []byte {
	b := make([]byte, 2, 2+len(x))
	binary.BigEndian.PutUint16(b, uint16(len(x)))
	return append(b, x...)
}

func seq(start byte, n int) []byte {
	b := make([]byte, n)
	for i := range b {
		b[i] = start + byte(i)
	}
	return b
}

func mustHex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}

func gcmSeal(key, nonce, pt, aad []byte) []byte {
	blk, _ := aes.NewCipher(key)
	g, _ := cipher.NewGCM(blk)
	return g.Seal(nil, nonce, pt, aad)
}

func gcmOpen(key, nonce, ct, aad []byte) ([]byte, error) {
	blk, _ := aes.NewCipher(key)
	g, _ := cipher.NewGCM(blk)
	return g.Open(nil, nonce, ct, aad)
}

func jq(s string) string { // JSON-escaped rendering used in the spec tables
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(s)
	return strings.TrimRight(buf.String(), "\n")
}

// ---------- vector registry & checks ----------

// vec is one §14 row: val is the exact spec-table cell text; raw is the
// decoded value when the spec renders it JSON-escaped (AAD / canonical strings).
type vec struct {
	id, val, raw string
	quoted       bool
}

var (
	vectors []vec
	checks  int
	fails   int
)

func put(id, val string) { vectors = append(vectors, vec{id: id, val: val, raw: val}) }

// putQ registers a vector the spec renders as a JSON-escaped string.
func putQ(id, raw string) {
	vectors = append(vectors, vec{id: id, val: jq(raw), raw: raw, quoted: true})
}

func check(name string, ok bool) {
	checks++
	if !ok {
		fails++
		fmt.Fprintf(os.Stderr, "SELF-CHECK FAIL: %s\n", name)
	}
}

// ---------- spec constructions ----------

const (
	roomID     = "00112233445566778899aabbccddeeff"
	deviceID   = "a0a1a2a3a4a5a6a7a8a9aaabacadaeaf"
	ownerDevID = "c0c1c2c3c4c5c6c7c8c9cacbcccdcecf"
	thirdDevID = "d0d1d2d3d4d5d6d7d8d9dadbdcdddedf"
	ts         = 1764057600

	maxBody      = 16 << 20 // 16 MiB envelope body
	maxHeader    = 4096     // inner header JSON
	maxRawBytes  = 12<<20 - 8<<10
	sasModulus   = 1000000
	relayBaseURL = "https://relay.example.com/polaclip"

	envelopeOverhead = 4 + maxHeader + 16 // §4.7 ENVELOPE_OVERHEAD
	publicMaxText    = 262144
	publicMaxImage   = 5242880

	// §7.1 pairing quotas (rc3 N2/N3).
	commitQuotaPerMode = 3 // per 120 s window, lan and invite counted separately
	sasAttempts        = 3 // host-side mismatched SAS entries before the window closes
)

// §10.5.1 profile defaults (D8).
var publicLimits = map[string]int{
	"max_text_bytes": publicMaxText, "max_image_bytes": publicMaxImage, "max_devices_per_room": 6,
	"max_clips_per_min": 60, "max_bytes_per_day": 209715200, "history_ttl_seconds": 600,
}
var privateLimits = map[string]int{
	"max_text_bytes": maxRawBytes, "max_image_bytes": maxRawBytes, "max_devices_per_room": 24,
	"max_clips_per_min": 0, "max_bytes_per_day": 0, "history_ttl_seconds": 0,
}

func defaultRooms(profile string) string {
	if profile == "public" {
		return "open"
	}
	return "token" // private (the default profile) never weakens -rooms
}

// ---------- §7.1 / §7.3 host pairing window model (rc3 N2/N3) ----------

type pairSession struct {
	mode string // "lan" | "invite"
	sas  string
	ok   bool // reveal matched commit and proof_J verified
}

type pairWindow struct {
	open      bool
	commits   map[string]int
	sessions  []pairSession
	sasMisses int
	slotToken []byte // invite slot token (HMAC(invite_token, "POLA3-SLOT-TOKEN"))
}

func newWindow(slotToken []byte) *pairWindow {
	return &pairWindow{open: true, commits: map[string]int{}, slotToken: slotToken}
}

// commit returns the HTTP status the hub/relay would answer.
func (w *pairWindow) commit(mode string, slotHeader []byte) int {
	if !w.open {
		return 404
	}
	if mode == "invite" && (slotHeader == nil || !hmac.Equal(slotHeader, w.slotToken)) {
		return 404 // indistinguishable from a closed window; consumes no quota
	}
	if mode == "lan" && slotHeader != nil {
		return 400
	}
	if w.commits[mode] >= commitQuotaPerMode {
		return 429
	}
	w.commits[mode]++
	return 200
}

// candidates implements the §7.3 rule: if any verified invite session exists,
// the entered SAS is compared only against verified invite sessions;
// otherwise only against verified lan sessions. Each set is <= 3 by quota.
func (w *pairWindow) candidates() []int {
	var inv, lan []int
	for i, s := range w.sessions {
		if !s.ok {
			continue
		}
		if s.mode == "invite" {
			inv = append(inv, i)
		} else {
			lan = append(lan, i)
		}
	}
	if len(inv) > 0 {
		return inv
	}
	return lan
}

// enterSAS returns (matched session index or -1, window still open).
func (w *pairWindow) enterSAS(code string) (int, bool) {
	if !w.open {
		return -1, false
	}
	match := -1
	n := 0
	for _, i := range w.candidates() {
		if hmac.Equal([]byte(w.sessions[i].sas), []byte(code)) {
			match = i
			n++
		}
	}
	switch {
	case n == 1:
		w.open = false // single success closes the window
		return match, false
	case n >= 2:
		w.open = false
		return -1, false
	}
	w.sasMisses++
	if w.sasMisses >= sasAttempts {
		w.open = false
	}
	return -1, w.open
}

type keys struct {
	prkG, content, groupMac                []byte
	prkO, ownerRelay, ownerLan             []byte
	prkD, relayAuth, lanAuth, wrap, dshash []byte
	content2                               []byte
}

func derive() keys {
	room := mustHex(roomID)
	devid := mustHex(deviceID)
	gs1, os_, ds, gs2 := seq(0x00, 32), seq(0x20, 32), seq(0x40, 32), seq(0x60, 32)
	var k keys
	k.prkG = hkdfExtract(room, gs1)
	k.content = hkdfExpand(k.prkG, append([]byte("polaclip/v3/content"), u32be(1)...), 32)
	k.groupMac = hkdfExpand(k.prkG, append([]byte("polaclip/v3/group-mac"), u32be(1)...), 32)
	k.prkO = hkdfExtract(room, os_)
	k.ownerRelay = hkdfExpand(k.prkO, []byte("polaclip/v3/owner-auth/relay"), 32)
	k.ownerLan = hkdfExpand(k.prkO, []byte("polaclip/v3/owner-auth/lan"), 32)
	k.prkD = hkdfExtract(append(append([]byte{}, room...), devid...), ds)
	k.relayAuth = hkdfExpand(k.prkD, []byte("polaclip/v3/device/relay-auth"), 32)
	k.lanAuth = hkdfExpand(k.prkD, []byte("polaclip/v3/device/lan-auth"), 32)
	k.wrap = hkdfExpand(k.prkD, []byte("polaclip/v3/device/wrap"), 32)
	k.dshash = sha(ds)
	prkG2 := hkdfExtract(room, gs2)
	k.content2 = hkdfExpand(prkG2, append([]byte("polaclip/v3/content"), u32be(2)...), 32)
	return k
}

// Outer envelope fields bound into the AAD (§4.2, 11 lines, no dedup_tag).
type outer struct {
	room      string
	epoch     uint32
	sender    string
	instance  string
	seq       uint64
	ts        int64
	metaKind  string
	ephemeral bool
	ttl       int
	target    string
}

func (o outer) aad() []byte {
	e := "0"
	if o.ephemeral {
		e = "1"
	}
	return []byte(strings.Join([]string{
		"POLA3-AAD", o.room, strconv.FormatUint(uint64(o.epoch), 10), o.sender, o.instance,
		strconv.FormatUint(o.seq, 10), strconv.FormatInt(o.ts, 10), o.metaKind, e,
		strconv.Itoa(o.ttl), o.target,
	}, "\n"))
}

func (o outer) json(nonce, ct string) string {
	return fmt.Sprintf(`{"v":3,"kind":"e2ee","alg":"A256GCM","room_id":"%s","key_epoch":%d,"sender_device_id":"%s","instance_id":"%s","seq":%d,"ts":%d,"meta_kind":"%s","ephemeral":%t,"ttl_seconds":%d,"target_device_id":"%s","nonce":"%s","ciphertext":"%s"}`,
		o.room, o.epoch, o.sender, o.instance, o.seq, o.ts, o.metaKind, o.ephemeral, o.ttl, o.target, nonce, ct)
}

// Inner binary framing (§4.3): u32be(len(header)) || header || raw || zero pad.
func innerHeader(kind, mime string, raw []byte) []byte {
	if mime != "" {
		return []byte(fmt.Sprintf(`{"v":3,"kind":"%s","mime":"%s","len":%d,"sha256":"%s"}`, kind, mime, len(raw), b64u(sha(raw))))
	}
	return []byte(fmt.Sprintf(`{"v":3,"kind":"%s","len":%d,"sha256":"%s"}`, kind, len(raw), b64u(sha(raw))))
}

func frame(header, raw []byte, pad int) []byte {
	out := append(u32be(uint32(len(header))), header...)
	out = append(out, raw...)
	return append(out, make([]byte, pad)...)
}

type hdr struct {
	V      int    `json:"v"`
	Kind   string `json:"kind"`
	Mime   string `json:"mime"`
	Len    int    `json:"len"`
	SHA256 string `json:"sha256"`
}

// parseInner implements the receiver rules of §4.3/§4.6.
func parseInner(pt []byte, o outer) (hdr, []byte, error) {
	var h hdr
	if len(pt) < 4 {
		return h, nil, fmt.Errorf("short")
	}
	hl := int(binary.BigEndian.Uint32(pt[:4]))
	if hl < 2 || hl > maxHeader || 4+hl > len(pt) {
		return h, nil, fmt.Errorf("bad header len")
	}
	if err := json.Unmarshal(pt[4:4+hl], &h); err != nil {
		return h, nil, err
	}
	rest := pt[4+hl:]
	if h.V != 3 || h.Len < 0 || h.Len > len(rest) || h.Len > maxRawBytes {
		return h, nil, fmt.Errorf("bad len")
	}
	for _, b := range rest[h.Len:] {
		if b != 0 {
			return h, nil, fmt.Errorf("nonzero pad")
		}
	}
	raw := rest[:h.Len]
	if h.SHA256 != b64u(sha(raw)) {
		return h, nil, fmt.Errorf("sha256 mismatch")
	}
	switch h.Kind {
	case "text":
		if o.metaKind != "text" {
			return h, nil, fmt.Errorf("kind mismatch")
		}
	case "otp":
		if o.metaKind != "text" || !o.ephemeral {
			return h, nil, fmt.Errorf("otp must be text+ephemeral")
		}
	case "image":
		if o.metaKind != "image" || h.Mime == "" {
			return h, nil, fmt.Errorf("kind mismatch")
		}
	default:
		return h, nil, fmt.Errorf("unknown kind")
	}
	return h, raw, nil
}

func canonical(first, method, path, rawQuery, dev string, ts int64, nonce string, body []byte) string {
	return strings.Join([]string{first, method, path, rawQuery, dev, strconv.FormatInt(ts, 10), nonce, hx(sha(body))}, "\n")
}

// signedPath implements §5.1 (S6): the signed path is the request path with the
// configured relay base URL's path prefix removed.
func signedPath(base, full string) string {
	b, _ := url.Parse(base)
	f, _ := url.Parse(full)
	return strings.TrimPrefix(f.EscapedPath(), strings.TrimRight(b.EscapedPath(), "/"))
}

func mboxAAD(kind, room, dev string, epoch uint32, rev uint64) []byte {
	return []byte(strings.Join([]string{"POLA3-MBOX", kind, room, dev,
		strconv.FormatUint(uint64(epoch), 10), strconv.FormatUint(rev, 10)}, "\n"))
}

func sas6(th, dh []byte) string {
	v := binary.BigEndian.Uint64(hkdfExpand(hkdfExtract(th, dh), []byte("polaclip/v3/pair/sas6"), 8))
	return fmt.Sprintf("%06d", v%sasModulus)
}

func main() {
	checkPath := flag.String("check", "", "path to PROTOCOL_V3.md; compare every §14 vector row against recomputed values")
	exportPath := flag.String("export-json", "", "write the machine-readable vector file (spec/v3/vectors.json) to this path")
	verifyPath := flag.String("verify-json", "", "compare an existing vectors.json against the recomputed vectors")
	quiet := flag.Bool("q", false, "do not print every vector")
	flag.Parse()

	// RFC 5869 A.1 sanity for the hand-written HKDF.
	{
		ikm := bytes.Repeat([]byte{0x0b}, 22)
		salt := mustHex("000102030405060708090a0b0c")
		info := mustHex("f0f1f2f3f4f5f6f7f8f9")
		okm := hkdfExpand(hkdfExtract(salt, ikm), info, 42)
		check("RFC5869 A.1", hx(okm) == "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865")
	}

	k := derive()
	put("K1", hx(k.prkG))
	put("K2", hx(k.content))
	put("K3", hx(k.groupMac))
	put("K4", hx(k.prkO))
	put("K5", hx(k.ownerRelay))
	put("K6", hx(k.ownerLan))
	// K7 (registry_key) withdrawn in rc3 (N1, single owner); number not reused.
	put("K8", hx(k.prkD))
	put("K9", hx(k.relayAuth))
	put("K10", hx(k.lanAuth))
	put("K11", hx(k.wrap))
	put("K12", b64u(k.dshash))
	put("K13", hx(k.content2))

	// ---------- E: envelopes ----------
	instance := b64u(seq(0xb0, 8))
	put("E1", instance)

	// E2–E11: text
	textRaw := []byte("hello polaclip")
	textHdr := innerHeader("text", "", textRaw)
	textInner := frame(textHdr, textRaw, 0)
	oText := outer{roomID, 1, deviceID, instance, 42, ts, "text", false, 0, ""}
	nonceText := seq(0x00, 12)
	ctText := gcmSeal(k.content, nonceText, textInner, oText.aad())
	envText := oText.json(b64u(nonceText), b64u(ctText))
	putQ("E2", string(oText.aad()))
	put("E3", hx(sha(oText.aad())))
	put("E4", string(textHdr))
	put("E5", hx(textInner))
	put("E6", b64u(nonceText))
	put("E7", b64u(ctText))
	put("E8", envText)
	cases.Envelopes = append(cases.Envelopes, envelopeCase{Name: "text",
		Vectors:       map[string]string{"aad": "E2", "header_json": "E4", "inner": "E5", "nonce": "E6", "ciphertext": "E7", "envelope_json": "E8"},
		ContentKeyHex: hx(k.content), Outer: outerOf(oText), AAD: string(oText.aad()), InnerKind: "text", RawHex: hx(textRaw),
		HeaderJSON: string(textHdr), InnerHex: hx(textInner), Nonce: b64u(nonceText), Ciphertext: b64u(ctText), EnvelopeJSON: envText})

	pt, err := gcmOpen(k.content, nonceText, ctText, oText.aad())
	check("E text decrypt", err == nil && bytes.Equal(pt, textInner))
	if h, raw, err := parseInner(pt, oText); true {
		check("E text parse", err == nil && h.Kind == "text" && bytes.Equal(raw, textRaw))
	}
	// receiver accepts zero padding, rejects non-zero padding
	padded := frame(textHdr, textRaw, 256-len(textInner))
	_, rawP, errP := parseInner(padded, oText)
	check("E zero pad accepted", errP == nil && bytes.Equal(rawP, textRaw))
	bad := append([]byte{}, padded...)
	bad[len(bad)-1] = 1
	_, _, errB := parseInner(bad, oText)
	check("E nonzero pad rejected", errB != nil)
	// envelope JSON must not carry dedup_tag and must be valid JSON
	var m map[string]any
	check("E8 valid JSON", json.Unmarshal([]byte(envText), &m) == nil && len(m) == 15)
	_, hasDedup := m["dedup_tag"]
	check("E8 no dedup_tag", !hasDedup && !strings.Contains(string(oText.aad()), "dedup"))

	// Tamper matrix (each MUST fail GCM authentication).
	tamper := map[string]func() error{
		"T1 ephemeral 0->1": func() error {
			o := oText
			o.ephemeral = true
			_, e := gcmOpen(k.content, nonceText, ctText, o.aad())
			return e
		},
		"T2 room_id": func() error {
			o := oText
			o.room = "ffeeddccbbaa99887766554433221100"
			_, e := gcmOpen(k.content, nonceText, ctText, o.aad())
			return e
		},
		"T3 meta_kind text->image": func() error {
			o := oText
			o.metaKind = "image"
			_, e := gcmOpen(k.content, nonceText, ctText, o.aad())
			return e
		},
		"T4 target broadcast->directed": func() error {
			o := oText
			o.target = ownerDevID
			_, e := gcmOpen(k.content, nonceText, ctText, o.aad())
			return e
		},
		"T5 seq 42->43": func() error { o := oText; o.seq = 43; _, e := gcmOpen(k.content, nonceText, ctText, o.aad()); return e },
		"T6 key_epoch label 1->2": func() error {
			o := oText
			o.epoch = 2
			_, e := gcmOpen(k.content, nonceText, ctText, o.aad())
			return e
		},
		"T7 ciphertext bitflip": func() error {
			c := append([]byte{}, ctText...)
			c[0] ^= 1
			_, e := gcmOpen(k.content, nonceText, c, oText.aad())
			return e
		},
		"T8 old/new epoch key (content_key_2)": func() error { _, e := gcmOpen(k.content2, nonceText, ctText, oText.aad()); return e },
	}
	for _, name := range []string{"T1 ephemeral 0->1", "T2 room_id", "T3 meta_kind text->image", "T4 target broadcast->directed", "T5 seq 42->43", "T6 key_epoch label 1->2", "T7 ciphertext bitflip", "T8 old/new epoch key (content_key_2)"} {
		check("tamper "+name, tamper[name]() != nil)
	}
	{
		mut := func(f func(o *outer)) []byte { o := oText; f(&o); return o.aad() }
		flip := append([]byte{}, ctText...)
		flip[0] ^= 1
		for _, t := range []struct {
			id, desc string
			key, ct  []byte
			aad      []byte
		}{
			{"T1", "AAD ephemeral 0->1", k.content, ctText, mut(func(o *outer) { o.ephemeral = true })},
			{"T2", "AAD room_id -> ffeeddccbbaa99887766554433221100", k.content, ctText, mut(func(o *outer) { o.room = "ffeeddccbbaa99887766554433221100" })},
			{"T3", "AAD meta_kind text->image", k.content, ctText, mut(func(o *outer) { o.metaKind = "image" })},
			{"T4", "AAD target_device_id \"\" -> owner (broadcast->directed)", k.content, ctText, mut(func(o *outer) { o.target = ownerDevID })},
			{"T5", "AAD seq 42->43", k.content, ctText, mut(func(o *outer) { o.seq = 43 })},
			{"T6", "AAD key_epoch 1->2 (key still K2)", k.content, ctText, mut(func(o *outer) { o.epoch = 2 })},
			{"T7", "ciphertext first byte bit-flip", k.content, flip, oText.aad()},
			{"T8", "decrypt epoch-1 ciphertext with content_key_2 (K13)", k.content2, ctText, oText.aad()},
		} {
			cases.Negative = append(cases.Negative, negGCM(t.id, "E", t.desc+" on E7", t.key, nonceText, t.ct, t.aad, "auth_fail"))
		}
		cases.Negative = append(cases.Negative,
			negativeCase{ID: "T9", Group: "E", Desc: "E5 zero-padded to 256 bytes", Op: "parse_inner", InnerHex: hx(padded), MetaKind: "text", Ephemeral: boolp(false), RawHex: hx(textRaw), Expect: "accept"},
			negativeCase{ID: "T10", Group: "E", Desc: "T9 with last pad byte 0x01", Op: "parse_inner", InnerHex: hx(bad), MetaKind: "text", Ephemeral: boolp(false), Expect: "reject"})
	}

	// E12–E15: OTP = outer meta_kind "text" + ephemeral, inner kind "otp"
	otpRaw := []byte("482916")
	otpHdr := innerHeader("otp", "", otpRaw)
	otpInner := frame(otpHdr, otpRaw, 0)
	oOtp := outer{roomID, 1, deviceID, instance, 43, ts, "text", true, 60, ""}
	nonceOtp := seq(0x40, 12)
	ctOtp := gcmSeal(k.content, nonceOtp, otpInner, oOtp.aad())
	putQ("E9", string(oOtp.aad()))
	put("E10", string(otpHdr))
	put("E11", b64u(nonceOtp))
	put("E12", b64u(ctOtp))
	ptO, errO := gcmOpen(k.content, nonceOtp, ctOtp, oOtp.aad())
	_, rawO, errO2 := parseInner(ptO, oOtp)
	check("E otp roundtrip", errO == nil && errO2 == nil && bytes.Equal(rawO, otpRaw))
	oOtpNE := oOtp
	oOtpNE.ephemeral = false
	_, _, errNE := parseInner(otpInner, oOtpNE)
	check("E otp without ephemeral rejected by inner rule", errNE != nil)
	cases.Negative = append(cases.Negative, negativeCase{ID: "T11", Group: "E", Desc: "otp inner (E10) with outer ephemeral=false", Op: "parse_inner",
		InnerHex: hx(otpInner), MetaKind: "text", Ephemeral: boolp(false), Expect: "reject"})
	cases.Envelopes = append(cases.Envelopes, envelopeCase{Name: "otp",
		Vectors:       map[string]string{"aad": "E9", "header_json": "E10", "nonce": "E11", "ciphertext": "E12"},
		ContentKeyHex: hx(k.content), Outer: outerOf(oOtp), AAD: string(oOtp.aad()), InnerKind: "otp", RawHex: hx(otpRaw),
		HeaderJSON: string(otpHdr), InnerHex: hx(otpInner), Nonce: b64u(nonceOtp), Ciphertext: b64u(ctOtp), EnvelopeJSON: oOtp.json(b64u(nonceOtp), b64u(ctOtp))})

	// E16–E20: image (binary framing, no inner base64)
	imgRaw := mustHex("89504e470d0a1a0a0000000d49484452")
	imgHdr := innerHeader("image", "image/png", imgRaw)
	imgInner := frame(imgHdr, imgRaw, 0)
	oImg := outer{roomID, 1, deviceID, instance, 44, ts, "image", false, 0, ownerDevID}
	nonceImg := seq(0x50, 12)
	ctImg := gcmSeal(k.content, nonceImg, imgInner, oImg.aad())
	putQ("E13", string(oImg.aad()))
	put("E14", string(imgHdr))
	put("E15", hx(imgInner))
	put("E16", b64u(nonceImg))
	put("E17", b64u(ctImg))
	ptI, errI := gcmOpen(k.content, nonceImg, ctImg, oImg.aad())
	hI, rawI, errI2 := parseInner(ptI, oImg)
	check("E image roundtrip", errI == nil && errI2 == nil && hI.Mime == "image/png" && bytes.Equal(rawI, imgRaw))
	check("E image ct = inner+16 (no base64 inflation)", len(ctImg) == len(imgInner)+16)
	cases.Envelopes = append(cases.Envelopes, envelopeCase{Name: "image",
		Vectors:       map[string]string{"aad": "E13", "header_json": "E14", "inner": "E15", "nonce": "E16", "ciphertext": "E17"},
		ContentKeyHex: hx(k.content), Outer: outerOf(oImg), AAD: string(oImg.aad()), InnerKind: "image", Mime: "image/png", RawHex: hx(imgRaw),
		HeaderJSON: string(imgHdr), InnerHex: hx(imgInner), Nonce: b64u(nonceImg), Ciphertext: b64u(ctImg), EnvelopeJSON: oImg.json(b64u(nonceImg), b64u(ctImg))})

	// L: size budget for §4.3 (S5).
	worst := outer{roomID, 4294967295, deviceID, instance, 9007199254740991, 9999999999, "image", false, 3600, ownerDevID}
	worstInner := 4 + maxHeader + maxRawBytes
	worstCT := base64.RawURLEncoding.EncodedLen(worstInner + 16)
	worstBody := len(worst.json(b64u(nonceImg), "")) + worstCT
	put("L1", strconv.Itoa(maxRawBytes))
	put("L2", strconv.Itoa(worstBody))
	put("L3", strconv.Itoa(worstCT))
	check("L worst-case body <= 16 MiB", worstBody <= maxBody)
	check("L worst-case ciphertext < worst-case body", worstCT < worstBody)

	// D8 relay profiles (§4.7, §10.5): relay-side ciphertext size test is
	// decoded_len(ciphertext) <= max_{meta_kind}_bytes + ENVELOPE_OVERHEAD.
	put("L4", strconv.Itoa(envelopeOverhead))
	put("L5", strconv.Itoa(publicMaxImage+envelopeOverhead))
	put("L6", strconv.Itoa(publicMaxText+envelopeOverhead))
	quotaBody := `{"error":"quota","limit":"max_image_bytes"}`
	put("L7", quotaBody)
	check("L4 = u32 prefix + MAX_HEADER + GCM tag", envelopeOverhead == 4+maxHeader+16)
	check("L private limits == MAX_RAW_BYTES", privateLimits["max_text_bytes"] == maxRawBytes && privateLimits["max_image_bytes"] == maxRawBytes)
	check("L public limits", publicLimits["max_text_bytes"] == 262144 && publicLimits["max_image_bytes"] == 5242880 &&
		publicLimits["max_devices_per_room"] == 6 && publicLimits["max_clips_per_min"] == 60 &&
		publicLimits["max_bytes_per_day"] == 209715200 && publicLimits["history_ttl_seconds"] == 600)
	check("L public limits within MAX_RAW_BYTES", publicLimits["max_text_bytes"] <= maxRawBytes && publicLimits["max_image_bytes"] <= maxRawBytes)
	check("L private worst case (= MAX_RAW_BYTES) passes relay size test", len(ctImg)-len(imgRaw) <= envelopeOverhead && 4+maxHeader+maxRawBytes+16 <= maxRawBytes+envelopeOverhead)
	// E17 (16 B PNG) passes the public test; a max-header inner one byte over
	// the public image limit fails it (client pre-check on raw_bytes is the
	// primary gate, §4.7).
	check("L E17 passes public image limit", len(ctImg) <= publicMaxImage+envelopeOverhead)
	check("L max-header raw=limit+1 fails public relay size test", 4+maxHeader+(publicMaxImage+1)+16 > publicMaxImage+envelopeOverhead)
	check("L max-header raw=limit passes public relay size test", 4+maxHeader+publicMaxImage+16 <= publicMaxImage+envelopeOverhead)
	var qb map[string]any
	check("L7 valid JSON with exactly error+limit", json.Unmarshal([]byte(quotaBody), &qb) == nil && len(qb) == 2)
	check("L private -rooms default = token", defaultRooms("private") == "token" && defaultRooms("public") == "open")
	{
		prof := func(l map[string]int, rooms string) map[string]any {
			m := map[string]any{"rooms": rooms, "rooms_per_ip_hour": 5}
			for k, v := range l {
				m[k] = v
			}
			return m
		}
		sc := func(profile, kind string, raw, limit int) sizeCheck {
			ct := 4 + maxHeader + raw + 16
			e := "accept"
			if ct > limit+envelopeOverhead {
				e = "quota"
			}
			return sizeCheck{profile, kind, maxHeader, raw, ct, limit + envelopeOverhead, e}
		}
		cases.Limits = limitsDoc{
			Constants: map[string]int{"MAX_BODY": maxBody, "MAX_HEADER": maxHeader, "MAX_RAW_BYTES": maxRawBytes, "ENVELOPE_OVERHEAD": envelopeOverhead,
				"COMMIT_QUOTA_PER_MODE": commitQuotaPerMode, "SAS_ATTEMPTS": sasAttempts, "PAIR_WINDOW_SECONDS": 120},
			Profiles: map[string]map[string]any{"public": prof(publicLimits, defaultRooms("public")), "private": prof(privateLimits, defaultRooms("private"))},
			Sizes: []sizeCheck{
				sc("public", "image", publicMaxImage, publicMaxImage), sc("public", "image", publicMaxImage+1, publicMaxImage),
				sc("public", "text", publicMaxText, publicMaxText), sc("public", "text", publicMaxText+1, publicMaxText),
				sc("private", "image", maxRawBytes, maxRawBytes),
			},
			QuotaBody: quotaBody,
			Limits:    []string{"max_text_bytes", "max_image_bytes", "max_devices_per_room", "max_clips_per_min", "max_bytes_per_day", "rooms_per_ip_hour"},
		}
	}

	// ---------- R: request signatures ----------
	reqNonce := b64u(seq(0x00, 16))
	clipPath := "/r/" + roomID + "/api/clip"
	put("R1", hx(sha([]byte(envText))))
	canon := canonical("POLA3-REQ", "POST", clipPath, "", deviceID, ts, reqNonce, []byte(envText))
	putQ("R2", canon)
	sig := b64u(mac(k.relayAuth, []byte(canon)))
	put("R3", sig)
	canonOwner := canonical("POLA3-OWNER", "POST", clipPath, "", deviceID, ts, reqNonce, []byte(envText))
	put("R4", b64u(mac(k.ownerRelay, []byte(canonOwner))))
	evQuery := "meta=1&since=AAECAwQF:7"
	canonEv := canonical("POLA3-REQ", "GET", "/r/"+roomID+"/api/events", evQuery, deviceID, ts, reqNonce, nil)
	putQ("R5", canonEv)
	put("R6", b64u(mac(k.relayAuth, []byte(canonEv))))
	canonLan := canonical("POLA3-REQ", "POST", "/api/clip", "", deviceID, ts, reqNonce, []byte(envText))
	put("R7", b64u(mac(k.groupMac, []byte(canonLan))))
	// S6: behind a path-prefix reverse proxy the signed path is unchanged.
	full := relayBaseURL + clipPath
	sp := signedPath(relayBaseURL, full)
	put("R8", full)
	put("R9", sp)
	check("R9 == R2 path (prefix stripped)", sp == clipPath)
	check("R3 invariant under base prefix", b64u(mac(k.relayAuth, []byte(canonical("POLA3-REQ", "POST", sp, "", deviceID, ts, reqNonce, []byte(envText))))) == sig)
	check("signing full path would differ", b64u(mac(k.relayAuth, []byte(canonical("POLA3-REQ", "POST", "/polaclip"+clipPath, "", deviceID, ts, reqNonce, []byte(envText))))) != sig)
	// S7: room init, signed by device key (possession) + admin key (token-gated mode).
	initBody := fmt.Sprintf(`{"owner_auth":"%s","device":{"device_id":"%s","relay_auth_key":"%s"},"epoch":1}`, b64u(k.ownerRelay), deviceID, b64u(k.relayAuth))
	initPath := "/r/" + roomID + "/api/room/init"
	adminToken := seq(0xe0, 32)
	put("R10", initBody)
	put("R11", b64u(mac(k.relayAuth, []byte(canonical("POLA3-REQ", "POST", initPath, "", deviceID, ts, reqNonce, []byte(initBody))))))
	put("R12", b64u(adminToken))
	put("R13", b64u(mac(adminToken, []byte(canonical("POLA3-ADMIN", "POST", initPath, "", deviceID, ts, reqNonce, []byte(initBody))))))
	var im map[string]any
	check("R10 valid JSON", json.Unmarshal([]byte(initBody), &im) == nil)
	{
		rc := func(id, label, method, path, q, body, keyRef string, key []byte) requestCase {
			c := canonical(label, method, path, q, deviceID, ts, reqNonce, []byte(body))
			return requestCase{id, label, method, path, q, deviceID, ts, reqNonce, body, hx(sha([]byte(body))), keyRef, hx(key), c, b64u(mac(key, []byte(c)))}
		}
		cases.Requests = []requestCase{
			rc("R3", "POLA3-REQ", "POST", clipPath, "", envText, "K9", k.relayAuth),
			rc("R4", "POLA3-OWNER", "POST", clipPath, "", envText, "K5", k.ownerRelay),
			rc("R6", "POLA3-REQ", "GET", "/r/"+roomID+"/api/events", evQuery, "", "K9", k.relayAuth),
			rc("R7", "POLA3-REQ", "POST", "/api/clip", "", envText, "K3", k.groupMac),
			rc("R11", "POLA3-REQ", "POST", initPath, "", initBody, "K9", k.relayAuth),
			rc("R13", "POLA3-ADMIN", "POST", initPath, "", initBody, "R12", adminToken),
		}
		unstripped := b64u(mac(k.relayAuth, []byte(canonical("POLA3-REQ", "POST", "/polaclip"+clipPath, "", deviceID, ts, reqNonce, []byte(envText)))))
		cases.BasePath = basePathCase{relayBaseURL, full, sp, sig, unstripped, unstripped != sig}
	}

	// ---------- X: mailbox (rekey / roster), LAN ----------
	nonceRk := seq(0x10, 12)
	rkAAD := mboxAAD("rekey", roomID, deviceID, 2, 2)
	roster2 := fmt.Sprintf(`[{"device_id":"%s","name":"Owner Mac","platform":"macos","role":"owner"},{"device_id":"%s","name":"Test Pixel","platform":"android","role":"member"}]`, ownerDevID, deviceID)
	rkPT := fmt.Sprintf(`{"v":3,"kind":"rekey","key_epoch":2,"roster_rev":2,"group_secret":"%s","roster":%s,"issued_by":"%s","ts":%d}`, b64u(seq(0x60, 32)), roster2, ownerDevID, ts)
	rkCT := gcmSeal(k.wrap, nonceRk, []byte(rkPT), rkAAD)
	putQ("X1", string(rkAAD))
	put("X2", rkPT)
	put("X3", b64u(rkCT))
	_, errRk := gcmOpen(k.wrap, nonceRk, rkCT, rkAAD)
	check("X rekey roundtrip", errRk == nil)
	_, errRk2 := gcmOpen(k.wrap, nonceRk, rkCT, mboxAAD("roster", roomID, deviceID, 2, 2))
	check("X rekey AAD kind tamper fails", errRk2 != nil)
	_, errRk3 := gcmOpen(k.wrap, nonceRk, rkCT, mboxAAD("rekey", roomID, deviceID, 2, 1))
	check("X rekey AAD roster_rev tamper fails", errRk3 != nil)
	_, errRk4 := gcmOpen(k.groupMac, nonceRk, rkCT, rkAAD)
	check("X rekey not openable with group key", errRk4 != nil)
	check("X2 valid JSON", json.Unmarshal([]byte(rkPT), &im) == nil)

	// X4–X6 (rc3): roster change after a third device enrolls (§6.3-4). v3.0 is
	// single-owner (N1): there is no promote/demote and no owner_secret/registry
	// in any mailbox plaintext.
	nonceRo := seq(0x18, 12)
	roAAD := mboxAAD("roster", roomID, deviceID, 1, 3)
	roster1 := fmt.Sprintf(`[{"device_id":"%s","name":"Owner Mac","platform":"macos","role":"owner"},{"device_id":"%s","name":"Test Pixel","platform":"android","role":"member"},{"device_id":"%s","name":"Office PC","platform":"windows","role":"member"}]`, ownerDevID, deviceID, thirdDevID)
	roPT := fmt.Sprintf(`{"v":3,"kind":"roster","key_epoch":1,"roster_rev":3,"roster":%s,"issued_by":"%s","ts":%d}`, roster1, ownerDevID, ts)
	roCT := gcmSeal(k.wrap, nonceRo, []byte(roPT), roAAD)
	putQ("X4", string(roAAD))
	put("X5", roPT)
	put("X6", b64u(roCT))
	_, errRo := gcmOpen(k.wrap, nonceRo, roCT, roAAD)
	check("X roster roundtrip", errRo == nil)
	check("X5 valid JSON", json.Unmarshal([]byte(roPT), &im) == nil)
	{
		mb := func(id, kind string, epoch uint32, rev uint64, nonce []byte, aad []byte, pt string, ct []byte) mailboxCase {
			msg := fmt.Sprintf(`{"v":3,"kind":"%s","room_id":"%s","device_id":"%s","key_epoch":%d,"roster_rev":%d,"nonce":"%s","ciphertext":"%s"}`,
				kind, roomID, deviceID, epoch, rev, b64u(nonce), b64u(ct))
			return mailboxCase{id, kind, deviceID, epoch, rev, hx(k.wrap), b64u(nonce), string(aad), pt, b64u(ct), json.RawMessage(msg)}
		}
		cases.Mailbox = []mailboxCase{
			mb("X3", "rekey", 2, 2, nonceRk, rkAAD, rkPT, rkCT),
			mb("X6", "roster", 1, 3, nonceRo, roAAD, roPT, roCT),
		}
		cases.Negative = append(cases.Negative,
			negGCM("X-N1", "X", "X3 opened with AAD kind=roster", k.wrap, nonceRk, rkCT, mboxAAD("roster", roomID, deviceID, 2, 2), "auth_fail"),
			negGCM("X-N2", "X", "X3 opened with AAD roster_rev=1", k.wrap, nonceRk, rkCT, mboxAAD("rekey", roomID, deviceID, 2, 1), "auth_fail"),
			negGCM("X-N3", "X", "X3 opened with group_mac_key_1 (K3)", k.groupMac, nonceRk, rkCT, rkAAD, "auth_fail"))
	}

	// ---------- single-owner invariants (N1) ----------
	for _, mb := range []struct{ name, pt string }{{"X2", rkPT}, {"X5", roPT}} {
		var mm struct {
			IssuedBy string `json:"issued_by"`
			Roster   []struct {
				DeviceID string `json:"device_id"`
				Role     string `json:"role"`
			} `json:"roster"`
		}
		var raw map[string]any
		_ = json.Unmarshal([]byte(mb.pt), &raw)
		_, hasOS := raw["owner_secret"]
		_, hasReg := raw["registry"]
		check(mb.name+" carries no owner_secret/registry", !hasOS && !hasReg)
		_ = json.Unmarshal([]byte(mb.pt), &mm)
		owners := 0
		for _, r := range mm.Roster {
			if r.Role == "owner" {
				owners++
				check(mb.name+" owner == issued_by", r.DeviceID == mm.IssuedBy)
			} else {
				check(mb.name+" non-owner role is member", r.Role == "member")
			}
		}
		check(mb.name+" exactly one owner", owners == 1)
	}
	// Kick/rekey: the rekey for the remaining member is sealed under that member's
	// wrap_key; a kicked device (different device_secret/device_id) cannot open it,
	// and the delivered group_secret_2 derives exactly K13.
	{
		kickedID := thirdDevID
		kickedPRK := hkdfExtract(append(mustHex(roomID), mustHex(kickedID)...), seq(0xd0, 32))
		kickedWrap := hkdfExpand(kickedPRK, []byte("polaclip/v3/device/wrap"), 32)
		_, eK := gcmOpen(kickedWrap, nonceRk, rkCT, rkAAD)
		check("N1 kicked device cannot open remaining member's rekey", eK != nil)
		_, eK2 := gcmOpen(kickedWrap, nonceRk, rkCT, mboxAAD("rekey", roomID, kickedID, 2, 2))
		check("N1 kicked device cannot open rekey even with own AAD", eK2 != nil)
		cases.Negative = append(cases.Negative,
			negGCM("X-N4", "X", "kicked device (d0..df, device_secret d0..ef) wrap_key opening X3", kickedWrap, nonceRk, rkCT, rkAAD, "auth_fail"),
			negGCM("X-N5", "X", "kicked device wrap_key opening X3 with its own recipient AAD", kickedWrap, nonceRk, rkCT, mboxAAD("rekey", roomID, kickedID, 2, 2), "auth_fail"))
		ptRk, _ := gcmOpen(k.wrap, nonceRk, rkCT, rkAAD)
		var rk struct {
			GroupSecret string `json:"group_secret"`
			KeyEpoch    uint32 `json:"key_epoch"`
		}
		_ = json.Unmarshal(ptRk, &rk)
		gs2, _ := base64.RawURLEncoding.DecodeString(rk.GroupSecret)
		ck2 := hkdfExpand(hkdfExtract(mustHex(roomID), gs2), append([]byte("polaclip/v3/content"), u32be(rk.KeyEpoch)...), 32)
		check("N1 rekey group_secret_2 derives K13", bytes.Equal(ck2, k.content2))
		check("N1 epoch-2 key differs from epoch-1 key", !bytes.Equal(ck2, k.content))
	}

	day := int64(ts / 86400)
	rt := mac(k.groupMac, []byte("POLA3-MDNS\n"+roomID+"\n"+strconv.FormatInt(day, 10)))[:8]
	put("X7", strconv.FormatInt(day, 10))
	put("X8", b64u(rt))
	helloN := seq(0x30, 16)
	put("X9", b64u(helloN))
	// n enters the MAC as its b64u ASCII form, exactly as carried in the query string.
	put("X10", b64u(mac(k.groupMac, []byte("POLA3-LAN-HELLO\n"+roomID+"\n"+deviceID+"\n"+b64u(helloN)))))
	lanURL := []byte("http://192.168.1.20:8766")
	nonceLh := seq(0x20, 12)
	lhAAD := []byte("POLA3-LANHINT\n" + roomID + "\n1\n" + deviceID)
	lhCT := gcmSeal(k.content, nonceLh, lanURL, lhAAD)
	lanHint := b64u(nonceLh) + "." + b64u(lhCT)
	put("X11", lanHint)
	check("X11 len <= 256", len(lanHint) <= 256)
	_, errLh := gcmOpen(k.content, nonceLh, lhCT, []byte("POLA3-LANHINT\n"+roomID+"\n1\n"+ownerDevID))
	check("X lan_hint device tamper fails", errLh != nil)
	{
		cases.Negative = append(cases.Negative, negGCM("X-N6", "X", "X11 lan_hint opened with owner device_id in AAD", k.content, nonceLh, lhCT,
			[]byte("POLA3-LANHINT\n"+roomID+"\n1\n"+ownerDevID), "auth_fail"))
		l := &cases.LAN
		l.LanHint.LanURL, l.LanHint.RoomID, l.LanHint.KeyEpoch, l.LanHint.DeviceID = string(lanURL), roomID, 1, deviceID
		l.LanHint.ContentKeyHex, l.LanHint.Nonce, l.LanHint.AAD, l.LanHint.Value = hx(k.content), b64u(nonceLh), string(lhAAD), lanHint
		hm := "POLA3-LAN-HELLO\n" + roomID + "\n" + deviceID + "\n" + b64u(helloN)
		l.Hello.RoomID, l.Hello.DeviceID, l.Hello.N, l.Hello.GroupMacHex = roomID, deviceID, b64u(helloN), hx(k.groupMac)
		l.Hello.Message, l.Hello.Proof = hm, b64u(mac(k.groupMac, []byte(hm)))
		mm := "POLA3-MDNS\n" + roomID + "\n" + strconv.FormatInt(day, 10)
		l.MDNS.RoomID, l.MDNS.Ts, l.MDNS.Day, l.MDNS.GroupMacHex, l.MDNS.Message, l.MDNS.Tag = roomID, ts, day, hx(k.groupMac), mm, b64u(rt)
	}

	// ---------- P: pairing ----------
	eJ := sha([]byte("polaclip-v3-test-eJ"))
	eH := sha([]byte("polaclip-v3-test-eH"))
	privJ, err1 := ecdh.P256().NewPrivateKey(eJ)
	privH, err2 := ecdh.P256().NewPrivateKey(eH)
	check("P scalars valid", err1 == nil && err2 == nil)
	EJ := privJ.PublicKey().Bytes()
	EH := privH.PublicKey().Bytes()
	zJ, _ := privJ.ECDH(privH.PublicKey())
	zH, _ := privH.ECDH(privJ.PublicKey())
	check("P ECDH symmetric", bytes.Equal(zJ, zH) && len(zJ) == 32 && len(EJ) == 65 && EJ[0] == 4)
	dh := sha(zJ)
	nJ, nH, sid := seq(0x70, 16), seq(0x80, 16), seq(0x90, 16)
	commit := sha(bytes.Join([][]byte{[]byte("POLA3-COMMIT"), lp(EJ), lp(nJ)}, nil))
	put("P1", hx(eJ))
	put("P2", hx(eH))
	put("P3", b64u(EJ))
	put("P4", b64u(EH))
	put("P5", hx(zJ))
	put("P6", hx(dh))
	put("P7", b64u(nJ))
	put("P8", b64u(nH))
	put("P9", b64u(sid))
	put("P10", b64u(commit))

	name, platform := []byte("Test Pixel"), []byte("android")
	inviteToken := seq(0xc0, 32)
	type pairOut struct {
		th, kSeal, kConf, proofJ, proofH []byte
		sas                              string
	}
	run := func(mode string, s []byte) pairOut {
		th := sha(bytes.Join([][]byte{[]byte("POLA3-PAIR"), lp(sid), lp(EH), lp(nH), lp(EJ), lp(nJ), lp(name), lp(platform), lp([]byte(mode))}, nil))
		okm := hkdfExpand(hkdfExtract(th, append(append([]byte{}, dh...), s...)), []byte("polaclip/v3/pair/keys"), 64)
		return pairOut{th, okm[:32], okm[32:], mac(okm[32:], []byte("POLA3-J"), th), mac(okm[32:], []byte("POLA3-H"), th), sas6(th, dh)}
	}
	lan := run("lan", nil)
	put("P11", hx(lan.th))
	put("P12", hx(lan.kSeal))
	put("P13", hx(lan.kConf))
	put("P14", b64u(lan.proofJ))
	put("P15", b64u(lan.proofH))
	put("P16", lan.sas)
	grantPT := []byte(`{"v":3,"room_id":"` + roomID + `"}`)
	nonceGr := seq(0xa0, 12)
	grantCT := gcmSeal(lan.kSeal, nonceGr, grantPT, append([]byte("POLA3-GRANT"), lan.th...))
	put("P17", b64u(grantCT))
	_, errG := gcmOpen(lan.kSeal, nonceGr, grantCT, append([]byte("POLA3-GRANT"), lan.th...))
	check("P grant roundtrip", errG == nil)

	inv := run("invite", inviteToken)
	put("P18", b64u(inviteToken))
	put("P19", hx(inv.th))
	put("P20", hx(inv.kSeal))
	put("P21", hx(inv.kConf))
	put("P22", b64u(inv.proofJ))
	put("P23", b64u(inv.proofH))
	put("P24", inv.sas)
	wrongTok := append([]byte{}, inviteToken...)
	wrongTok[31] ^= 0x01
	wrong := run("invite", wrongTok)
	put("P25", b64u(wrong.proofJ))
	check("P wrong invite_token -> proof_J mismatch", !hmac.Equal(wrong.proofJ, inv.proofJ))
	check("P SAS independent of S (same mode)", wrong.sas == inv.sas)
	check("P mode bound into TH", !bytes.Equal(lan.th, inv.th))
	slotToken := mac(inviteToken, []byte("POLA3-SLOT-TOKEN"))
	put("P26", b64u(slotToken))
	put("P27", b64u(sha(slotToken)))
	check("P SAS 6 digits", len(lan.sas) == 6 && len(inv.sas) == 6)
	{
		p := &cases.Pairing
		p.Name, p.Platform, p.EJPrivHex, p.EHPrivHex = string(name), string(platform), hx(eJ), hx(eH)
		p.EJ, p.EH, p.ZHex, p.DHHex = b64u(EJ), b64u(EH), hx(zJ), hx(dh)
		p.NJ, p.NH, p.SessionID, p.Commit = b64u(nJ), b64u(nH), b64u(sid), b64u(commit)
		pm := func(mode string, s []byte, o pairOut) pairMode {
			return pairMode{mode, hx(s), hx(o.th), hx(o.kSeal), hx(o.kConf), b64u(o.proofJ), b64u(o.proofH), o.sas}
		}
		p.Modes = []pairMode{pm("lan", nil, lan), pm("invite", inviteToken, inv)}
		p.Grant.Mode, p.Grant.Plaintext, p.Grant.Nonce = "lan", string(grantPT), b64u(nonceGr)
		p.Grant.AADHex, p.Grant.Ciphertext = hx(append([]byte("POLA3-GRANT"), lan.th...)), b64u(grantCT)
		p.InviteToken, p.SlotToken, p.SlotTokenHash = b64u(inviteToken), b64u(slotToken), b64u(sha(slotToken))
		p.WrongInviteToken, p.WrongProofJ = b64u(wrongTok), b64u(wrong.proofJ)
		cases.Negative = append(cases.Negative,
			negativeCase{ID: "P-N1", Group: "P", Desc: "proof_J computed with invite_token last byte ^0x01 (P25) MUST NOT equal P22; host rejects", Op: "proof",
				Got: b64u(wrong.proofJ), MustDiffer: b64u(inv.proofJ), Expect: "mismatch"},
			negGCM("P-N2", "P", "lan grant (P17) opened with invite k_seal (P20)", inv.kSeal, nonceGr, grantCT, append([]byte("POLA3-GRANT"), lan.th...), "auth_fail"),
			negGCM("P-N3", "P", "lan grant (P17) opened with AAD bound to invite TH (P19)", lan.kSeal, nonceGr, grantCT, append([]byte("POLA3-GRANT"), inv.th...), "auth_fail"))
	}

	// ---------- N2: slot token on LAN hub + separate commit quotas ----------
	{
		w := newWindow(slotToken)
		check("N2 invite commit without slot token -> 404", w.commit("invite", nil) == 404)
		check("N2 invite commit with wrong slot token -> 404", w.commit("invite", mac(wrongTok, []byte("POLA3-SLOT-TOKEN"))) == 404)
		check("N2 lan commit carrying slot token -> 400", w.commit("lan", slotToken) == 400)
		for i := 0; i < 3; i++ {
			w.commit("lan", nil)
		}
		check("N2 4th lan commit -> 429", w.commit("lan", nil) == 429)
		check("N2 invite still available after lan quota exhausted", w.commit("invite", slotToken) == 200)
		w.commit("invite", slotToken)
		w.commit("invite", slotToken)
		check("N2 4th invite commit -> 429", w.commit("invite", slotToken) == 429)
		check("N2 rejected commits consumed no quota", w.commits["lan"] == 3 && w.commits["invite"] == 3)
	}
	{
		w := newWindow(slotToken)
		sc := pwScenario{Name: "N2 slot token + separate lan/invite commit quotas"}
		step := func(mode, slot string) {
			var hdr []byte
			switch slot {
			case "valid":
				hdr = slotToken
			case "wrong":
				hdr = mac(wrongTok, []byte("POLA3-SLOT-TOKEN"))
			}
			sc.Steps = append(sc.Steps, pwStep{Op: "commit", Mode: mode, SlotToken: slot, Status: w.commit(mode, hdr)})
		}
		step("invite", "none")
		step("invite", "wrong")
		step("lan", "valid")
		for i := 0; i < 4; i++ {
			step("lan", "none")
		}
		for i := 0; i < 4; i++ {
			step("invite", "valid")
		}
		sc.Commits = map[string]int{"lan": w.commits["lan"], "invite": w.commits["invite"]}
		cases.PairWindow = append(cases.PairWindow, sc)
	}
	// ---------- N3: 3 SAS attempts; candidate set bounded by one mode's quota ----------
	{
		w := newWindow(slotToken)
		w.sessions = []pairSession{{"lan", "111111", true}, {"lan", "222222", true}, {"lan", "333333", true}, {"invite", inv.sas, true}}
		check("N3 candidates = verified invite sessions only", len(w.candidates()) == 1)
		_, open1 := w.enterSAS("111111") // attacker lan SAS is never compared while an invite session exists
		_, open2 := w.enterSAS("000000")
		check("N3 first two misses keep window open", open1 && open2 && w.sasMisses == 2)
		idx, open3 := w.enterSAS(inv.sas)
		check("N3 third attempt matching invite session succeeds and closes", idx == 3 && !open3)

		w2 := newWindow(slotToken)
		w2.sessions = []pairSession{{"lan", lan.sas, true}, {"lan", "999999", false}}
		check("N3 unverified sessions are never candidates", len(w2.candidates()) == 1)
		for i := 0; i < 2; i++ {
			w2.enterSAS("123456")
		}
		_, still := w2.enterSAS("654321")
		check("N3 third miss closes window", !still && !w2.open)
		check("N3 closed window rejects further commits", w2.commit("lan", nil) == 404)

		w3 := newWindow(slotToken)
		w3.sessions = []pairSession{{"lan", "424242", true}, {"lan", "424242", true}}
		idx3, open4 := w3.enterSAS("424242")
		check("N3 >=2 matches closes window without enrolling", idx3 == -1 && !open4)

		// §7.1 bound: <= quota-per-mode sessions x attempts / 10^6.
		bound := float64(commitQuotaPerMode*sasAttempts) / sasModulus
		check("N3 bound = 9e-6 and < 1e-5", bound == 9e-6 && bound < 1e-5)
	}
	{
		rec := func(name string, ss []pairSession, codes []string, extraCommit bool) {
			w := newWindow(slotToken)
			w.sessions = ss
			sc := pwScenario{Name: name}
			for _, s := range ss {
				sc.Sessions = append(sc.Sessions, pwSession{s.mode, s.sas, s.ok})
			}
			for _, c := range codes {
				idx, open := w.enterSAS(c)
				sc.Steps = append(sc.Steps, pwStep{Op: "enter_sas", SAS: c, Match: intp(idx), WindowOpen: boolp(open)})
			}
			if extraCommit {
				sc.Steps = append(sc.Steps, pwStep{Op: "commit", Mode: "lan", SlotToken: "none", Status: w.commit("lan", nil)})
			}
			cases.PairWindow = append(cases.PairWindow, sc)
		}
		rec("N3 invite candidates only; two misses keep window; third matches and closes",
			[]pairSession{{"lan", "111111", true}, {"lan", "222222", true}, {"lan", "333333", true}, {"invite", inv.sas, true}},
			[]string{"111111", "000000", inv.sas}, false)
		rec("N3 unverified sessions never match; third miss closes; later commit 404",
			[]pairSession{{"lan", lan.sas, true}, {"lan", "999999", false}}, []string{"123456", "999999", "654321"}, true)
		rec("N3 >=2 simultaneous matches close the window without enrolling",
			[]pairSession{{"lan", "424242", true}, {"lan", "424242", true}}, []string{"424242"}, false)
	}

	// ---------- output ----------
	if !*quiet {
		for _, v := range vectors {
			fmt.Printf("%-4s %s\n", v.id, v.val)
		}
	}
	fmt.Printf("\nvectors: %d, self-checks: %d, self-check failures: %d\n", len(vectors), checks, fails)

	if *checkPath != "" {
		matched, mism := compareSpec(*checkPath)
		fmt.Printf("spec compare: %d/%d vectors matched, %d mismatched/missing\n", matched, len(vectors), mism)
		if mism > 0 {
			fails++
		}
	}
	if *exportPath != "" {
		if fails > 0 {
			fmt.Fprintln(os.Stderr, "refusing to export: self-check failures")
			os.Exit(1)
		}
		if err := exportJSON(*exportPath); err != nil {
			fmt.Fprintln(os.Stderr, "export:", err)
			os.Exit(1)
		}
		fmt.Printf("exported %d vectors + %d negative cases to %s\n", len(vectors), len(cases.Negative), *exportPath)
	}
	if *verifyPath != "" {
		matched, mism := verifyJSON(*verifyPath)
		fmt.Printf("json compare: %d/%d vectors matched, %d mismatched/missing\n", matched, len(vectors), mism)
		if mism > 0 {
			fails++
		}
	}
	if fails > 0 {
		os.Exit(1)
	}
}

// compareSpec scans §14 table rows `| ID | … | `value` |` and compares the last
// backticked cell with the recomputed vector.
func compareSpec(path string) (int, int) {
	f, err := os.Open(path)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 0, len(vectors)
	}
	defer f.Close()
	got := map[string]string{}
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 1<<20), 1<<20)
	in14 := false
	for sc.Scan() {
		line := sc.Text()
		if strings.HasPrefix(line, "## ") {
			in14 = strings.HasPrefix(line, "## 14.")
		}
		if !in14 || !strings.HasPrefix(line, "| ") {
			continue
		}
		cells := strings.Split(strings.Trim(line, "|"), " | ")
		if len(cells) < 2 {
			continue
		}
		id := strings.TrimSpace(cells[0])
		last := strings.TrimSpace(cells[len(cells)-1])
		if strings.HasPrefix(last, "`") && strings.HasSuffix(last, "`") && len(last) >= 2 {
			got[id] = last[1 : len(last)-1]
		}
	}
	matched, mism := 0, 0
	for _, v := range vectors {
		g, ok := got[v.id]
		switch {
		case !ok:
			mism++
			fmt.Fprintf(os.Stderr, "SPEC MISSING: %s\n", v.id)
		case g != v.val:
			mism++
			fmt.Fprintf(os.Stderr, "SPEC MISMATCH: %s\n  spec: %s\n  calc: %s\n", v.id, g, v.val)
		default:
			matched++
		}
	}
	return matched, mism
}
