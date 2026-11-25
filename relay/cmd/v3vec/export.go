package main

// Machine-readable export of the §14 vectors (spec/v3/vectors.json).
//
//	go run ./cmd/v3vec -q -export-json ../spec/v3/vectors.json
//	go run ./cmd/v3vec -q -check ../PROTOCOL_V3.md -verify-json ../spec/v3/vectors.json
//
// The file is the single conformance oracle that macOS, Windows, Android,
// iOS and the Go relay (internal/v3proto) assert in their unit tests. It is
// deterministic: re-exporting from the same spec revision is byte-identical.

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

const (
	specVersion = "v3.0-rc3"
	fileSchema  = "polaclip-v3-vectors/1"
)

// vecMeta: id -> {name, encoding}. Encodings: hex | b64u | utf8 | decimal | url | lan_hint.
var vecMeta = map[string][2]string{
	"K1": {"PRK_g", "hex"}, "K2": {"content_key_1", "hex"}, "K3": {"group_mac_key_1", "hex"},
	"K4": {"PRK_o", "hex"}, "K5": {"owner_auth_relay", "hex"}, "K6": {"owner_auth_lan", "hex"},
	"K8": {"PRK_d", "hex"}, "K9": {"relay_auth_key", "hex"}, "K10": {"lan_auth_key", "hex"},
	"K11": {"wrap_key", "hex"}, "K12": {"device_secret_hash", "b64u"}, "K13": {"content_key_2", "hex"},

	"E1": {"instance_id", "b64u"}, "E2": {"text AAD", "utf8"}, "E3": {"SHA-256(text AAD)", "hex"},
	"E4": {"text inner header_json", "utf8"}, "E5": {"text inner (unpadded)", "hex"}, "E6": {"text nonce", "b64u"},
	"E7": {"text ciphertext", "b64u"}, "E8": {"text envelope JSON (exact bytes)", "utf8"},
	"E9": {"otp AAD", "utf8"}, "E10": {"otp inner header_json", "utf8"}, "E11": {"otp nonce", "b64u"},
	"E12": {"otp ciphertext", "b64u"}, "E13": {"image AAD (targeted)", "utf8"}, "E14": {"image inner header_json", "utf8"},
	"E15": {"image inner", "hex"}, "E16": {"image nonce", "b64u"}, "E17": {"image ciphertext", "b64u"},

	"L1": {"MAX_RAW_BYTES", "decimal"}, "L2": {"worst-case envelope body bytes", "decimal"},
	"L3": {"worst-case ciphertext b64u chars", "decimal"}, "L4": {"ENVELOPE_OVERHEAD", "decimal"},
	"L5": {"public relay image ciphertext limit (decoded bytes)", "decimal"},
	"L6": {"public relay text/otp ciphertext limit (decoded bytes)", "decimal"},
	"L7": {"429 quota body (exact bytes)", "utf8"},

	"R1": {"SHA-256(E8)", "hex"}, "R2": {"canonical_req POST relay clip", "utf8"}, "R3": {"X-Pola-Sig (K9)", "b64u"},
	"R4": {"X-Pola-Owner-Sig (K5)", "b64u"}, "R5": {"canonical_req GET events", "utf8"}, "R6": {"R5 X-Pola-Sig (K9)", "b64u"},
	"R7": {"LAN direct grp signature (K3)", "b64u"}, "R8": {"full URL behind base path", "url"},
	"R9": {"signed path (base stripped)", "utf8"}, "R10": {"room/init body (exact bytes)", "utf8"},
	"R11": {"room/init X-Pola-Sig (K9)", "b64u"}, "R12": {"admin token", "b64u"}, "R13": {"room/init X-Pola-Admin-Sig", "b64u"},

	"X1": {"rekey mailbox AAD", "utf8"}, "X2": {"rekey plaintext (exact bytes)", "utf8"}, "X3": {"rekey ciphertext (K11)", "b64u"},
	"X4": {"roster mailbox AAD", "utf8"}, "X5": {"roster plaintext (exact bytes)", "utf8"}, "X6": {"roster ciphertext (K11)", "b64u"},
	"X7": {"mDNS rt day", "decimal"}, "X8": {"mDNS rt", "b64u"}, "X9": {"LAN hello n", "b64u"},
	"X10": {"LAN hello proof (K3)", "b64u"}, "X11": {"lan_hint", "lan_hint"},

	"P1": {"eJ private scalar", "hex"}, "P2": {"eH private scalar", "hex"}, "P3": {"EJ (SEC1 uncompressed)", "b64u"},
	"P4": {"EH (SEC1 uncompressed)", "b64u"}, "P5": {"Z", "hex"}, "P6": {"dh = SHA-256(Z)", "hex"},
	"P7": {"nJ", "b64u"}, "P8": {"nH", "b64u"}, "P9": {"session_id", "b64u"}, "P10": {"commit", "b64u"},
	"P11": {"lan TH", "hex"}, "P12": {"lan k_seal", "hex"}, "P13": {"lan k_confirm", "hex"}, "P14": {"lan proof_J", "b64u"},
	"P15": {"lan proof_H", "b64u"}, "P16": {"lan SAS", "decimal"}, "P17": {"lan grant ciphertext", "b64u"},
	"P18": {"invite_token", "b64u"}, "P19": {"invite TH", "hex"}, "P20": {"invite k_seal", "hex"},
	"P21": {"invite k_confirm", "hex"}, "P22": {"invite proof_J", "b64u"}, "P23": {"invite proof_H", "b64u"},
	"P24": {"invite SAS", "decimal"}, "P25": {"proof_J with wrong invite_token (negative)", "b64u"},
	"P26": {"slot_token", "b64u"}, "P27": {"slot_token_hash", "b64u"},
}

// ---------- document model ----------

type jsonVector struct {
	ID       string `json:"id"`
	Group    string `json:"group"`
	Name     string `json:"name"`
	Encoding string `json:"encoding"`
	Value    string `json:"value"`
	SpecForm string `json:"spec_form,omitempty"` // JSON-escaped rendering used in PROTOCOL_V3.md
}

type inputsDoc struct {
	RoomID             string `json:"room_id"`
	DeviceID           string `json:"device_id"`
	OwnerDeviceID      string `json:"owner_device_id"`
	ThirdDeviceID      string `json:"third_device_id"`
	GroupSecret1Hex    string `json:"group_secret_1_hex"`
	OwnerSecretHex     string `json:"owner_secret_hex"`
	DeviceSecretHex    string `json:"device_secret_hex"`
	GroupSecret2Hex    string `json:"group_secret_2_hex"`
	ThirdDeviceSecret  string `json:"third_device_secret_hex"`
	Ts                 int64  `json:"ts"`
	InstanceIDHex      string `json:"instance_id_hex"`
	RequestNonceHex    string `json:"request_nonce_hex"`
	AdminTokenHex      string `json:"admin_token_hex"`
	InviteTokenHex     string `json:"invite_token_hex"`
	RelayBaseURL       string `json:"relay_base_url"`
	PairName           string `json:"pair_name"`
	PairPlatform       string `json:"pair_platform"`
	LanURL             string `json:"lan_url"`
	LanHelloNHex       string `json:"lan_hello_n_hex"`
	EnvelopeOuterNotes string `json:"note"`
}

type outerDoc struct {
	V              int    `json:"v"`
	Kind           string `json:"kind"`
	Alg            string `json:"alg"`
	RoomID         string `json:"room_id"`
	KeyEpoch       uint32 `json:"key_epoch"`
	SenderDeviceID string `json:"sender_device_id"`
	InstanceID     string `json:"instance_id"`
	Seq            uint64 `json:"seq"`
	Ts             int64  `json:"ts"`
	MetaKind       string `json:"meta_kind"`
	Ephemeral      bool   `json:"ephemeral"`
	TTLSeconds     int    `json:"ttl_seconds"`
	TargetDeviceID string `json:"target_device_id"`
}

func outerOf(o outer) outerDoc {
	return outerDoc{3, "e2ee", "A256GCM", o.room, o.epoch, o.sender, o.instance, o.seq, o.ts, o.metaKind, o.ephemeral, o.ttl, o.target}
}

type envelopeCase struct {
	Name          string            `json:"name"`
	Vectors       map[string]string `json:"vectors"`
	ContentKeyHex string            `json:"content_key_hex"`
	Outer         outerDoc          `json:"outer"`
	AAD           string            `json:"aad"`
	InnerKind     string            `json:"inner_kind"`
	Mime          string            `json:"mime,omitempty"`
	RawHex        string            `json:"raw_hex"`
	HeaderJSON    string            `json:"header_json"`
	InnerHex      string            `json:"inner_hex"`
	Nonce         string            `json:"nonce"`
	Ciphertext    string            `json:"ciphertext"`
	EnvelopeJSON  string            `json:"envelope_json"`
}

// negativeCase is a tamper / negative test. op:
//
//	gcm_open    — AES-256-GCM open(key, nonce, ciphertext, aad) MUST give `expect`
//	parse_inner — §4.3 receiver parse of inner_hex under (meta_kind, ephemeral)
//	proof       — HMAC proof comparison
type negativeCase struct {
	ID         string `json:"id"`
	Group      string `json:"group"`
	Desc       string `json:"desc"`
	Op         string `json:"op"`
	KeyHex     string `json:"key_hex,omitempty"`
	Nonce      string `json:"nonce,omitempty"`
	Ciphertext string `json:"ciphertext,omitempty"`
	AADHex     string `json:"aad_hex,omitempty"`
	InnerHex   string `json:"inner_hex,omitempty"`
	MetaKind   string `json:"meta_kind,omitempty"`
	Ephemeral  *bool  `json:"ephemeral,omitempty"`
	RawHex     string `json:"expect_raw_hex,omitempty"`
	Got        string `json:"value,omitempty"`
	MustDiffer string `json:"must_differ_from,omitempty"`
	Expect     string `json:"expect"` // auth_fail | accept | reject | mismatch
}

type requestCase struct {
	ID         string `json:"id"`
	Label      string `json:"label"`
	Method     string `json:"method"`
	Path       string `json:"path"`
	RawQuery   string `json:"raw_query"`
	DeviceID   string `json:"device_id"`
	Ts         int64  `json:"ts"`
	Nonce      string `json:"nonce"`
	Body       string `json:"body"`
	BodySHA256 string `json:"body_sha256"`
	KeyRef     string `json:"key_ref"`
	KeyHex     string `json:"key_hex"`
	Canonical  string `json:"canonical"`
	Signature  string `json:"signature"`
}

type basePathCase struct {
	Base             string `json:"base"`
	FullURL          string `json:"full_url"`
	SignedPath       string `json:"signed_path"`
	Signature        string `json:"signature"`
	UnstrippedSig    string `json:"signature_if_prefix_signed"`
	UnstrippedDiffer bool   `json:"unstripped_differs"`
}

type mailboxCase struct {
	ID         string          `json:"id"`
	Kind       string          `json:"kind"`
	Recipient  string          `json:"recipient_device_id"`
	KeyEpoch   uint32          `json:"key_epoch"`
	RosterRev  uint64          `json:"roster_rev"`
	WrapKeyHex string          `json:"wrap_key_hex"`
	Nonce      string          `json:"nonce"`
	AAD        string          `json:"aad"`
	Plaintext  string          `json:"plaintext"`
	Ciphertext string          `json:"ciphertext"`
	Message    json.RawMessage `json:"message"`
}

type lanDoc struct {
	LanHint struct {
		LanURL        string `json:"lan_url"`
		RoomID        string `json:"room_id"`
		KeyEpoch      uint32 `json:"key_epoch"`
		DeviceID      string `json:"device_id"`
		ContentKeyHex string `json:"content_key_hex"`
		Nonce         string `json:"nonce"`
		AAD           string `json:"aad"`
		Value         string `json:"value"`
	} `json:"lan_hint"`
	Hello struct {
		RoomID      string `json:"room_id"`
		DeviceID    string `json:"device_id"`
		N           string `json:"n"`
		GroupMacHex string `json:"group_mac_key_hex"`
		Message     string `json:"message"`
		Proof       string `json:"proof"`
	} `json:"hello"`
	MDNS struct {
		RoomID      string `json:"room_id"`
		Ts          int64  `json:"ts"`
		Day         int64  `json:"day"`
		GroupMacHex string `json:"group_mac_key_hex"`
		Message     string `json:"message"`
		Tag         string `json:"rt"`
	} `json:"mdns"`
}

type pairMode struct {
	Mode     string `json:"mode"`
	SHex     string `json:"s_hex"`
	TH       string `json:"th_hex"`
	KSeal    string `json:"k_seal_hex"`
	KConfirm string `json:"k_confirm_hex"`
	ProofJ   string `json:"proof_j"`
	ProofH   string `json:"proof_h"`
	SAS      string `json:"sas"`
}

type pairingDoc struct {
	Name      string     `json:"name"`
	Platform  string     `json:"platform"`
	EJPrivHex string     `json:"ej_private_hex"`
	EHPrivHex string     `json:"eh_private_hex"`
	EJ        string     `json:"EJ"`
	EH        string     `json:"EH"`
	ZHex      string     `json:"z_hex"`
	DHHex     string     `json:"dh_hex"`
	NJ        string     `json:"nJ"`
	NH        string     `json:"nH"`
	SessionID string     `json:"session_id"`
	Commit    string     `json:"commit"`
	Modes     []pairMode `json:"modes"`
	Grant     struct {
		Mode       string `json:"mode"`
		Plaintext  string `json:"plaintext"`
		Nonce      string `json:"nonce"`
		AADHex     string `json:"aad_hex"`
		Ciphertext string `json:"ciphertext"`
	} `json:"grant"`
	InviteToken      string `json:"invite_token"`
	SlotToken        string `json:"slot_token"`
	SlotTokenHash    string `json:"slot_token_hash"`
	WrongInviteToken string `json:"wrong_invite_token"`
	WrongProofJ      string `json:"wrong_proof_j"`
}

type pwSession struct {
	Mode     string `json:"mode"`
	SAS      string `json:"sas"`
	Verified bool   `json:"verified"`
}

type pwStep struct {
	Op         string `json:"op"` // commit | enter_sas
	Mode       string `json:"mode,omitempty"`
	SlotToken  string `json:"slot_token,omitempty"` // none | valid | wrong
	SAS        string `json:"sas,omitempty"`
	Status     int    `json:"expect_status,omitempty"`
	Match      *int   `json:"expect_match,omitempty"` // index into sessions, -1 = none
	WindowOpen *bool  `json:"expect_window_open,omitempty"`
}

type pwScenario struct {
	Name     string         `json:"name"`
	Sessions []pwSession    `json:"sessions,omitempty"`
	Steps    []pwStep       `json:"steps"`
	Commits  map[string]int `json:"expect_commits,omitempty"`
}

type sizeCheck struct {
	Profile   string `json:"profile"`
	MetaKind  string `json:"meta_kind"`
	HeaderLen int    `json:"header_len"`
	RawLen    int    `json:"raw_len"`
	CTLen     int    `json:"ciphertext_decoded_len"`
	Limit     int    `json:"relay_limit"`
	Expect    string `json:"expect"` // accept | quota
}

type limitsDoc struct {
	Constants map[string]int            `json:"constants"`
	Profiles  map[string]map[string]any `json:"profiles"`
	Sizes     []sizeCheck               `json:"size_checks"`
	QuotaBody string                    `json:"quota_body_example"`
	Limits    []string                  `json:"quota_limit_values"`
}

type casesDoc struct {
	Envelopes  []envelopeCase `json:"envelopes"`
	Negative   []negativeCase `json:"negative"`
	Requests   []requestCase  `json:"requests"`
	BasePath   basePathCase   `json:"base_path"`
	Mailbox    []mailboxCase  `json:"mailbox"`
	LAN        lanDoc         `json:"lan"`
	Pairing    pairingDoc     `json:"pairing"`
	PairWindow []pwScenario   `json:"pair_window"`
	Limits     limitsDoc      `json:"limits"`
}

type vectorsDoc struct {
	Schema      string       `json:"schema"`
	Protocol    int          `json:"protocol"`
	SpecVersion string       `json:"spec_version"`
	Generator   string       `json:"generator"`
	Notes       []string     `json:"notes"`
	Inputs      inputsDoc    `json:"inputs"`
	Count       int          `json:"vector_count"`
	Vectors     []jsonVector `json:"vectors"`
	Cases       *casesDoc    `json:"cases"`
	SelfChecks  int          `json:"generator_self_checks"`
}

var cases = &casesDoc{}

func negGCM(id, group, desc string, key, nonce, ct, aad []byte, expect string) negativeCase {
	return negativeCase{ID: id, Group: group, Desc: desc, Op: "gcm_open", KeyHex: hx(key), Nonce: b64u(nonce),
		Ciphertext: b64u(ct), AADHex: hx(aad), Expect: expect}
}

func boolp(b bool) *bool { return &b }
func intp(i int) *int    { return &i }

func buildDoc() vectorsDoc {
	d := vectorsDoc{
		Schema: fileSchema, Protocol: 3, SpecVersion: specVersion, Generator: "relay/cmd/v3vec (Go stdlib)",
		Notes: []string{
			"Generated by `go run ./cmd/v3vec -q -export-json ../spec/v3/vectors.json` from relay/; do not edit by hand.",
			"vectors[] are exactly the PROTOCOL_V3.md §14 rows (K7 withdrawn in rc3, N1). value is the decoded value; spec_form (when present) is the JSON-escaped rendering used in the spec table.",
			"Encodings: hex = lowercase hex; b64u = base64url without padding; utf8 = exact bytes as a JSON string; decimal = ASCII integer; url = absolute URL; lan_hint = b64u(nonce) '.' b64u(ct).",
			"cases.* give every input needed to recompute the vectors plus negative (tamper) cases T1-T11, mailbox / lan_hint / pairing negatives, the §7.1 pairing-window model (N2/N3) and the §10.5 profile limits.",
			"aad_hex is used where an AAD contains raw bytes (pairing grant); otherwise aad is the exact UTF-8 string.",
		},
		Count:      len(vectors),
		Cases:      cases,
		SelfChecks: checks,
	}
	d.Inputs = inputsDoc{
		RoomID: roomID, DeviceID: deviceID, OwnerDeviceID: ownerDevID, ThirdDeviceID: thirdDevID,
		GroupSecret1Hex: hx(seq(0x00, 32)), OwnerSecretHex: hx(seq(0x20, 32)), DeviceSecretHex: hx(seq(0x40, 32)),
		GroupSecret2Hex: hx(seq(0x60, 32)), ThirdDeviceSecret: hx(seq(0xd0, 32)), Ts: ts,
		InstanceIDHex: hx(seq(0xb0, 8)), RequestNonceHex: hx(seq(0x00, 16)), AdminTokenHex: hx(seq(0xe0, 32)),
		InviteTokenHex: hx(seq(0xc0, 32)), RelayBaseURL: relayBaseURL, PairName: "Test Pixel", PairPlatform: "android",
		LanURL: "http://192.168.1.20:8766", LanHelloNHex: hx(seq(0x30, 16)),
		EnvelopeOuterNotes: "device_id is the member (joiner); keys K1-K13 derive from these secrets per §3.2",
	}
	for _, v := range vectors {
		m, ok := vecMeta[v.id]
		if !ok {
			panic("no metadata for " + v.id)
		}
		jv := jsonVector{ID: v.id, Group: v.id[:1], Name: m[0], Encoding: m[1], Value: v.raw}
		if v.quoted {
			jv.SpecForm = v.val
		}
		d.Vectors = append(d.Vectors, jv)
	}
	return d
}

func marshalDoc(d vectorsDoc) ([]byte, error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	if err := enc.Encode(d); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}

func exportJSON(path string) error {
	b, err := marshalDoc(buildDoc())
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, b, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// verifyJSON reloads a vectors.json and compares every vector (decoded value
// and spec rendering) plus the full document bytes with a fresh export.
func verifyJSON(path string) (int, int) {
	b, err := os.ReadFile(path)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 0, len(vectors)
	}
	var d vectorsDoc
	if err := json.Unmarshal(b, &d); err != nil {
		fmt.Fprintln(os.Stderr, "json:", err)
		return 0, len(vectors)
	}
	got := map[string]jsonVector{}
	for _, v := range d.Vectors {
		got[v.ID] = v
	}
	matched, mism := 0, 0
	for _, v := range vectors {
		g, ok := got[v.id]
		spec := g.Value
		if g.SpecForm != "" {
			spec = g.SpecForm
			if jq(g.Value) != g.SpecForm {
				ok = false
			}
		}
		switch {
		case !ok:
			mism++
			fmt.Fprintf(os.Stderr, "JSON MISSING/INCONSISTENT: %s\n", v.id)
		case g.Value != v.raw || spec != v.val:
			mism++
			fmt.Fprintf(os.Stderr, "JSON MISMATCH: %s\n  json: %s\n  calc: %s\n", v.id, g.Value, v.raw)
		default:
			matched++
		}
	}
	if d.Count != len(vectors) || len(d.Vectors) != len(vectors) {
		mism++
		fmt.Fprintf(os.Stderr, "JSON vector count %d/%d != %d\n", d.Count, len(d.Vectors), len(vectors))
	}
	fresh, _ := marshalDoc(buildDoc())
	if !bytes.Equal(fresh, b) {
		mism++
		fmt.Fprintln(os.Stderr, "JSON document differs from a fresh export (cases or metadata drifted); re-run -export-json")
	}
	return matched, mism
}

var _ = strings.TrimSpace
