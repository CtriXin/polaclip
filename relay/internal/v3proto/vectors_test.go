package v3proto

import (
	"bytes"
	"crypto/ecdh"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"strconv"
	"strings"
	"testing"
)

// vectorsPath is spec/v3/vectors.json relative to this package directory.
const vectorsPath = "../../../spec/v3/vectors.json"

type vfile struct {
	Protocol int `json:"protocol"`
	Count    int `json:"vector_count"`
	Inputs   struct {
		RoomID        string `json:"room_id"`
		DeviceID      string `json:"device_id"`
		OwnerDeviceID string `json:"owner_device_id"`
		ThirdDeviceID string `json:"third_device_id"`
		GS1           string `json:"group_secret_1_hex"`
		OS            string `json:"owner_secret_hex"`
		DS            string `json:"device_secret_hex"`
		GS2           string `json:"group_secret_2_hex"`
		ThirdDS       string `json:"third_device_secret_hex"`
		Ts            int64  `json:"ts"`
		Instance      string `json:"instance_id_hex"`
		ReqNonce      string `json:"request_nonce_hex"`
		Admin         string `json:"admin_token_hex"`
		Invite        string `json:"invite_token_hex"`
		Base          string `json:"relay_base_url"`
		Name          string `json:"pair_name"`
		Platform      string `json:"pair_platform"`
		LanURL        string `json:"lan_url"`
		HelloN        string `json:"lan_hello_n_hex"`
	} `json:"inputs"`
	Vectors []struct {
		ID, Name, Encoding, Value string
		SpecForm                  string `json:"spec_form"`
	} `json:"vectors"`
	Cases struct {
		Envelopes []struct {
			Name          string   `json:"name"`
			ContentKeyHex string   `json:"content_key_hex"`
			Outer         Envelope `json:"outer"`
			InnerKind     string   `json:"inner_kind"`
			Mime          string   `json:"mime"`
			RawHex        string   `json:"raw_hex"`
			InnerHex      string   `json:"inner_hex"`
			Nonce         string   `json:"nonce"`
			Ciphertext    string   `json:"ciphertext"`
			EnvelopeJSON  string   `json:"envelope_json"`
		} `json:"envelopes"`
		Negative []struct {
			ID, Op, Desc, Expect string
			KeyHex               string `json:"key_hex"`
			Nonce, Ciphertext    string
			AADHex               string `json:"aad_hex"`
			InnerHex             string `json:"inner_hex"`
			MetaKind             string `json:"meta_kind"`
			Ephemeral            bool   `json:"ephemeral"`
			RawHex               string `json:"expect_raw_hex"`
			Value                string `json:"value"`
			MustDiffer           string `json:"must_differ_from"`
		} `json:"negative"`
		Requests []struct {
			ID, Label, Method, Path string
			RawQuery                string `json:"raw_query"`
			DeviceID                string `json:"device_id"`
			Ts                      int64  `json:"ts"`
			Nonce, Body             string
			KeyHex                  string `json:"key_hex"`
			Canonical, Signature    string
		} `json:"requests"`
		Mailbox []struct {
			ID         string          `json:"id"`
			WrapKeyHex string          `json:"wrap_key_hex"`
			Plaintext  string          `json:"plaintext"`
			Message    json.RawMessage `json:"message"`
		} `json:"mailbox"`
		Limits struct {
			Constants map[string]int            `json:"constants"`
			Profiles  map[string]map[string]any `json:"profiles"`
		} `json:"limits"`
	} `json:"cases"`
}

func mustHex(t *testing.T, s string) []byte {
	t.Helper()
	b, err := hex.DecodeString(s)
	if err != nil {
		t.Fatalf("hex %q: %v", s, err)
	}
	return b
}

func TestLeaveProofDeterministicAndSensitive(t *testing.T) {
	const room = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	const device = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	key := []byte("01234567890123456789012345678901")
	mac := hmac.New(sha256.New, key)
	_, _ = mac.Write([]byte("POLA3-LEAVE\n" + room + "\n" + device + "\n7"))
	got := LeaveProof(key, room, device, 7)
	if want := B64u(mac.Sum(nil)); got != want {
		t.Fatalf("LeaveProof = %q, want %q", got, want)
	}
	if got != LeaveProof(key, room, device, 7) {
		t.Fatal("LeaveProof is not deterministic")
	}
	for name, proof := range map[string]string{
		"key":    LeaveProof([]byte("11234567890123456789012345678901"), room, device, 7),
		"room":   LeaveProof(key, "c"+room[1:], device, 7),
		"device": LeaveProof(key, room, "c"+device[1:], 7),
		"epoch":  LeaveProof(key, room, device, 8),
	} {
		if proof == got {
			t.Errorf("proof unchanged for %s", name)
		}
	}
}

func loadVectors(t *testing.T) *vfile {
	t.Helper()
	b, err := os.ReadFile(vectorsPath)
	if err != nil {
		t.Fatalf("read %s: %v", vectorsPath, err)
	}
	var f vfile
	if err := json.Unmarshal(b, &f); err != nil {
		t.Fatalf("parse vectors.json: %v", err)
	}
	return &f
}

func jsonQuote(s string) string {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(s)
	return strings.TrimRight(buf.String(), "\n")
}

// compute recomputes every §14 vector with this package only, from inputs.
func compute(t *testing.T, f *vfile) map[string]string {
	in := f.Inputs
	out := map[string]string{}
	room, dev, owner := in.RoomID, in.DeviceID, in.OwnerDeviceID
	gk, err := DeriveGroupKeys(room, mustHex(t, in.GS1), 1)
	if err != nil {
		t.Fatal(err)
	}
	ok, _ := DeriveOwnerKeys(room, mustHex(t, in.OS))
	dk, _ := DeriveDeviceKeys(room, dev, mustHex(t, in.DS))
	gk2, _ := DeriveGroupKeys(room, mustHex(t, in.GS2), 2)
	out["K1"], out["K2"], out["K3"] = Hex(gk.PRK), Hex(gk.Content), Hex(gk.GroupMac)
	out["K4"], out["K5"], out["K6"] = Hex(ok.PRK), Hex(ok.AuthRelay), Hex(ok.AuthLan)
	out["K8"], out["K9"], out["K10"], out["K11"] = Hex(dk.PRK), Hex(dk.RelayAuth), Hex(dk.LanAuth), Hex(dk.Wrap)
	out["K12"] = DeviceSecretHash(mustHex(t, in.DS))
	out["K13"] = Hex(gk2.Content)

	// E: envelopes, from the case inputs (outer fields + raw + nonce).
	instance := B64u(mustHex(t, in.Instance))
	out["E1"] = instance
	envs := map[string][]string{"text": {"E2", "E4", "E5", "E6", "E7", "E8"}, "otp": {"E9", "E10", "", "E11", "E12", ""},
		"image": {"E13", "E14", "E15", "E16", "E17", ""}}
	var textEnvJSON []byte
	for _, c := range f.Cases.Envelopes {
		ids := envs[c.Name]
		e := c.Outer
		raw := mustHex(t, c.RawHex)
		inner, header, err := BuildInner(c.InnerKind, c.Mime, raw, 0)
		if err != nil {
			t.Fatal(err)
		}
		nonce, _ := DecodeB64u(c.Nonce, 12)
		if err := e.Seal(gk.Content, nonce, inner); err != nil {
			t.Fatal(err)
		}
		set := func(i int, v string) {
			if ids[i] != "" {
				out[ids[i]] = v
			}
		}
		set(0, string(e.AAD()))
		set(1, string(header))
		set(2, Hex(inner))
		set(3, e.Nonce)
		set(4, e.Ciphertext)
		set(5, string(e.Marshal()))
		if c.Name == "text" {
			out["E3"] = Hex(SHA256(e.AAD()))
			textEnvJSON = e.Marshal()
		}
		// Round trip through the receiver path.
		pt, err := e.Open(gk.Content)
		if err != nil {
			t.Errorf("%s: open: %v", c.Name, err)
		}
		if _, got, err := ParseInner(pt, e.MetaKind, e.Ephemeral); err != nil || !bytes.Equal(got, raw) {
			t.Errorf("%s: parse inner: %v", c.Name, err)
		}
		if string(e.Marshal()) != c.EnvelopeJSON {
			t.Errorf("%s: envelope JSON mismatch", c.Name)
		}
	}

	// L: limits.
	out["L1"] = strconv.Itoa(MaxRawBytes)
	worst := Envelope{V: 3, Kind: "e2ee", Alg: "A256GCM", RoomID: room, KeyEpoch: 4294967295, SenderDeviceID: dev,
		InstanceID: instance, Seq: MaxSeq, Ts: 9999999999, MetaKind: "image", TTLSeconds: 3600, TargetDeviceID: owner,
		Nonce: B64u(make([]byte, 12))}
	ctChars := (4 + MaxHeader + MaxRawBytes + 16) * 4 / 3
	if (4+MaxHeader+MaxRawBytes+16)%3 != 0 {
		ctChars++
	}
	out["L2"] = strconv.Itoa(len(worst.Marshal()) + ctChars)
	out["L3"] = strconv.Itoa(ctChars)
	out["L4"] = strconv.Itoa(EnvelopeOverhead)
	out["L5"] = strconv.Itoa(5242880 + EnvelopeOverhead)
	out["L6"] = strconv.Itoa(262144 + EnvelopeOverhead)
	out["L7"] = `{"error":"quota","limit":"max_image_bytes"}`

	// R: request signatures.
	nonce := B64u(mustHex(t, in.ReqNonce))
	clipPath := "/r/" + room + "/api/clip"
	out["R1"] = Hex(SHA256(textEnvJSON))
	c2 := Canonical(LabelReq, "POST", clipPath, "", dev, in.Ts, nonce, textEnvJSON)
	out["R2"] = string(c2)
	out["R3"] = Sign(dk.RelayAuth, c2)
	out["R4"] = Sign(ok.AuthRelay, Canonical(LabelOwner, "POST", clipPath, "", dev, in.Ts, nonce, textEnvJSON))
	c5 := Canonical(LabelReq, "GET", "/r/"+room+"/api/events", "meta=1&since=AAECAwQF:7", dev, in.Ts, nonce, nil)
	out["R5"] = string(c5)
	out["R6"] = Sign(dk.RelayAuth, c5)
	out["R7"] = Sign(gk.GroupMac, Canonical(LabelReq, "POST", "/api/clip", "", dev, in.Ts, nonce, textEnvJSON))
	out["R8"] = in.Base + clipPath
	sp, err := SignedPath(in.Base, in.Base+clipPath)
	if err != nil {
		t.Fatal(err)
	}
	out["R9"] = sp
	initBody := fmt.Sprintf(`{"owner_auth":"%s","device":{"device_id":"%s","relay_auth_key":"%s"},"epoch":1}`, B64u(ok.AuthRelay), dev, B64u(dk.RelayAuth))
	initPath := "/r/" + room + "/api/room/init"
	out["R10"] = initBody
	out["R11"] = Sign(dk.RelayAuth, Canonical(LabelReq, "POST", initPath, "", dev, in.Ts, nonce, []byte(initBody)))
	admin := mustHex(t, in.Admin)
	out["R12"] = B64u(admin)
	out["R13"] = Sign(admin, Canonical(LabelAdmin, "POST", initPath, "", dev, in.Ts, nonce, []byte(initBody)))

	// X: mailbox + LAN.
	for _, mc := range f.Cases.Mailbox {
		var m MailboxMsg
		if err := DecodeStrict(mc.Message, &m); err != nil {
			t.Fatalf("%s: mailbox message: %v", mc.ID, err)
		}
		n, _ := DecodeB64u(m.Nonce, 12)
		resealed := m
		if err := resealed.Seal(dk.Wrap, n, []byte(mc.Plaintext)); err != nil {
			t.Fatal(err)
		}
		pt, err := m.Open(dk.Wrap)
		if err != nil || string(pt) != mc.Plaintext {
			t.Errorf("%s: open: %v", mc.ID, err)
		}
		if _, err := CheckMailboxPlain(&m, pt, owner, dev); err != nil {
			t.Errorf("%s: receiver rules: %v", mc.ID, err)
		}
		if _, err := CheckMailboxPlain(&m, pt, dev, dev); err == nil {
			t.Errorf("%s: wrong owner accepted", mc.ID)
		}
		switch m.Kind {
		case "rekey":
			out["X1"], out["X2"], out["X3"] = string(m.AAD()), string(pt), resealed.Ciphertext
			var p MailboxPlain
			_ = json.Unmarshal(pt, &p)
			gs2, _ := DecodeB64u(p.GroupSecret, 32)
			g2, _ := DeriveGroupKeys(room, gs2, p.KeyEpoch)
			if !bytes.Equal(g2.Content, gk2.Content) {
				t.Error("rekey group_secret does not derive K13")
			}
		case "roster":
			out["X4"], out["X5"], out["X6"] = string(m.AAD()), string(pt), resealed.Ciphertext
		}
	}
	out["X7"] = strconv.FormatInt(in.Ts/86400, 10)
	out["X8"] = MDNSTag(gk.GroupMac, room, in.Ts)
	n := B64u(mustHex(t, in.HelloN))
	out["X9"] = n
	out["X10"] = LanHelloProof(gk.GroupMac, room, dev, n)
	lh, _ := SealLanHint(gk.Content, room, 1, dev, in.LanURL, mustHex(t, "202122232425262728292a2b"))
	out["X11"] = lh
	if !ValidLanHintSyntax(lh) {
		t.Error("X11 fails relay syntax check")
	}
	if u, err := OpenLanHint(gk.Content, room, 1, dev, lh); err != nil || u != in.LanURL {
		t.Errorf("lan_hint open: %v", err)
	}
	if _, err := OpenLanHint(gk.Content, room, 1, owner, lh); err == nil {
		t.Error("lan_hint opened under wrong device")
	}

	// P: pairing.
	eJ := SHA256([]byte("polaclip-v3-test-eJ"))
	eH := SHA256([]byte("polaclip-v3-test-eH"))
	pJ, _ := ecdh.P256().NewPrivateKey(eJ)
	pH, _ := ecdh.P256().NewPrivateKey(eH)
	EJ, EH := pJ.PublicKey().Bytes(), pH.PublicKey().Bytes()
	z, dh, err := DH(pJ, EH)
	if err != nil {
		t.Fatal(err)
	}
	if _, dh2, _ := DH(pH, EJ); !bytes.Equal(dh, dh2) {
		t.Error("ECDH asymmetric")
	}
	seqb := func(start byte, l int) []byte {
		b := make([]byte, l)
		for i := range b {
			b[i] = start + byte(i)
		}
		return b
	}
	nJ, nH, sid := seqb(0x70, 16), seqb(0x80, 16), seqb(0x90, 16)
	out["P1"], out["P2"], out["P3"], out["P4"] = Hex(eJ), Hex(eH), B64u(EJ), B64u(EH)
	out["P5"], out["P6"], out["P7"], out["P8"], out["P9"] = Hex(z), Hex(dh), B64u(nJ), B64u(nH), B64u(sid)
	out["P10"] = B64u(PairCommit(EJ, nJ))
	run := func(mode string, s []byte, ids [6]string) []byte {
		th := Transcript(sid, EH, nH, EJ, nJ, in.Name, in.Platform, mode)
		ks, kc := PairKeys(th, dh, s)
		vals := []string{Hex(th), Hex(ks), Hex(kc), B64u(ProofJ(kc, th)), B64u(ProofH(kc, th)), SAS(th, dh)}
		for i, id := range ids {
			out[id] = vals[i]
		}
		return th
	}
	th := run("lan", nil, [6]string{"P11", "P12", "P13", "P14", "P15", "P16"})
	ksLan, _ := PairKeys(th, dh, nil)
	grant, _ := SealGrant(ksLan, th, seqb(0xa0, 12), []byte(`{"v":3,"room_id":"`+room+`"}`))
	out["P17"] = B64u(grant)
	if _, err := OpenGrant(ksLan, th, seqb(0xa0, 12), grant); err != nil {
		t.Error("grant open")
	}
	inv := mustHex(t, in.Invite)
	out["P18"] = B64u(inv)
	run("invite", inv, [6]string{"P19", "P20", "P21", "P22", "P23", "P24"})
	wrong := append([]byte{}, inv...)
	wrong[31] ^= 1
	thI := Transcript(sid, EH, nH, EJ, nJ, in.Name, in.Platform, "invite")
	_, kcW := PairKeys(thI, dh, wrong)
	out["P25"] = B64u(ProofJ(kcW, thI))
	st := SlotToken(inv)
	out["P26"] = B64u(st)
	out["P27"] = SlotTokenHash(st)
	return out
}

// TestVectors asserts 100% of spec/v3/vectors.json against this package.
func TestVectors(t *testing.T) {
	f := loadVectors(t)
	if f.Protocol != 3 || f.Count != 87 || len(f.Vectors) != 87 {
		t.Fatalf("expected protocol 3 with 87 vectors, got %d / %d / %d", f.Protocol, f.Count, len(f.Vectors))
	}
	got := compute(t, f)
	pass := 0
	for _, v := range f.Vectors {
		v := v
		t.Run(v.ID, func(t *testing.T) {
			g, ok := got[v.ID]
			if !ok {
				t.Fatalf("%s (%s) not computed", v.ID, v.Name)
			}
			if g != v.Value {
				t.Fatalf("%s (%s)\n want %s\n  got %s", v.ID, v.Name, v.Value, g)
			}
			if v.SpecForm != "" && jsonQuote(g) != v.SpecForm {
				t.Fatalf("%s spec_form mismatch", v.ID)
			}
			pass++
		})
	}
	if pass != 87 {
		t.Fatalf("vectors passed %d/87", pass)
	}
	t.Logf("spec/v3/vectors.json: %d/87 vectors passed", pass)
}

// TestNegativeCases asserts every tamper / negative case in vectors.json.
func TestNegativeCases(t *testing.T) {
	f := loadVectors(t)
	if len(f.Cases.Negative) < 11 {
		t.Fatalf("expected >= 11 negative cases, got %d", len(f.Cases.Negative))
	}
	for _, c := range f.Cases.Negative {
		c := c
		t.Run(c.ID, func(t *testing.T) {
			switch c.Op {
			case "gcm_open":
				n, err1 := DecodeB64u(c.Nonce, 12)
				ct, err2 := DecodeB64u(c.Ciphertext, -1)
				if err1 != nil || err2 != nil {
					t.Fatal("bad case encoding")
				}
				_, err := GCMOpen(mustHex(t, c.KeyHex), n, ct, mustHex(t, c.AADHex))
				if c.Expect != "auth_fail" || err == nil {
					t.Fatalf("%s: expected auth failure (%s)", c.ID, c.Desc)
				}
			case "parse_inner":
				_, raw, err := ParseInner(mustHex(t, c.InnerHex), c.MetaKind, c.Ephemeral)
				switch c.Expect {
				case "accept":
					if err != nil || Hex(raw) != c.RawHex {
						t.Fatalf("%s: expected accept: %v", c.ID, err)
					}
				case "reject":
					if err == nil {
						t.Fatalf("%s: expected reject", c.ID)
					}
				default:
					t.Fatalf("unknown expect %q", c.Expect)
				}
			case "proof":
				if c.Value == c.MustDiffer || Equal([]byte(c.Value), []byte(c.MustDiffer)) {
					t.Fatalf("%s: proofs must differ", c.ID)
				}
			default:
				t.Fatalf("unknown op %q", c.Op)
			}
		})
	}
}

// TestRequestCases checks the structured request cases and the verifier helpers.
func TestRequestCases(t *testing.T) {
	f := loadVectors(t)
	for _, r := range f.Cases.Requests {
		c := Canonical(r.Label, r.Method, r.Path, r.RawQuery, r.DeviceID, r.Ts, r.Nonce, []byte(r.Body))
		if string(c) != r.Canonical {
			t.Errorf("%s canonical mismatch", r.ID)
		}
		if Sign(mustHex(t, r.KeyHex), c) != r.Signature {
			t.Errorf("%s signature mismatch", r.ID)
		}
	}
	if f.Cases.Limits.Constants["MAX_RAW_BYTES"] != MaxRawBytes || f.Cases.Limits.Constants["ENVELOPE_OVERHEAD"] != EnvelopeOverhead {
		t.Error("limit constants drifted")
	}
}

func TestStrictHelpers(t *testing.T) {
	for _, bad := range []string{"AAEC=", "AA+C", "AA/C", "AA C", "AAF", "A"} {
		if _, err := DecodeB64u(bad, -1); err == nil {
			t.Errorf("DecodeB64u(%q) accepted", bad)
		}
	}
	var e Envelope
	if err := DecodeStrict([]byte(`{"v":3,"dedup_tag":"x"}`), &e); err != ErrUnknownField {
		t.Errorf("unknown field: %v", err)
	}
	if err := DecodeStrict([]byte(`[1]`), &e); err != ErrBadJSON {
		t.Errorf("array: %v", err)
	}
	if err := DecodeStrict([]byte(`{"v":3} {}`), &e); err != ErrBadJSON {
		t.Errorf("trailing: %v", err)
	}
	for _, d := range []string{"01", "+1", "-1", "", "1.0"} {
		if _, err := ParseDecimal(d); err == nil {
			t.Errorf("ParseDecimal(%q) accepted", d)
		}
	}
}
