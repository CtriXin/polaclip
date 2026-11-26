package main

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"testing"

	"polaclip-relay/internal/v3proto"
)

// PinSync v1 (PROTOCOL_V3.md §18) rides the ordinary v3 envelope:
// meta_kind "text", ephemeral true, ttl_seconds 60, inner kind "pin". The
// relay needs no PinSync code — these tests pin down the two relay behaviours
// PinSync depends on: live SSE delivery to online peers, and that the traffic
// never reaches history / GET clip / raw / catch-up (§4.5-6).

// pinEnvelope seals a PinSync message exactly as a client does: inner kind
// "pin", zero-padded to padTo bytes, outer text + ephemeral + ttl 60.
func (d *dev) pinEnvelope(t *testing.T, g *group, body []byte, padTo int, target string) []byte {
	t.Helper()
	inner, _, err := v3proto.BuildInner("pin", "", body, padTo)
	if err != nil {
		t.Fatal(err)
	}
	d.seq++
	e := v3proto.Envelope{V: 3, Kind: "e2ee", Alg: "A256GCM", RoomID: d.room, KeyEpoch: g.epoch, SenderDeviceID: d.id,
		InstanceID: d.instance, Seq: d.seq, Ts: d.e.clk.Now().Unix(), MetaKind: "text", Ephemeral: true, TTLSeconds: 60,
		TargetDeviceID: target}
	if err := e.Seal(g.keys.Content, rnd(12), inner); err != nil {
		t.Fatal(err)
	}
	return e.Marshal()
}

// openPin decrypts an SSE clip event and returns the PinSync body, checking
// the carriage rules a receiver enforces (the reference ParseInner knows only
// text / otp / image, so the frame is parsed here).
func openPin(t *testing.T, g *group, data []byte, wantTarget string, wantInnerLen int) []byte {
	t.Helper()
	var e v3proto.Envelope
	if err := json.Unmarshal(data, &e); err != nil {
		t.Fatal(err)
	}
	if e.MetaKind != "text" || !e.Ephemeral || e.TTLSeconds != 60 || e.TargetDeviceID != wantTarget {
		t.Fatalf("pin outer: meta_kind=%s ephemeral=%v ttl=%d target=%q", e.MetaKind, e.Ephemeral, e.TTLSeconds, e.TargetDeviceID)
	}
	inner, err := e.Open(g.keys.Content)
	if err != nil {
		t.Fatalf("open pin envelope: %v", err)
	}
	if len(inner) != wantInnerLen {
		t.Fatalf("pin inner is %d bytes, want the %d-byte bucket", len(inner), wantInnerLen)
	}
	hl := int(binary.BigEndian.Uint32(inner[:4]))
	var h v3proto.InnerHeader
	if err := json.Unmarshal(inner[4:4+hl], &h); err != nil {
		t.Fatal(err)
	}
	if h.V != 3 || h.Kind != "pin" || h.Mime != "" {
		t.Fatalf("pin header: %s", inner[4:4+hl])
	}
	body := inner[4+hl : 4+hl+h.Len]
	if h.SHA256 != v3proto.B64u(v3proto.SHA256(body)) {
		t.Fatal("pin header sha256")
	}
	for _, z := range inner[4+hl+h.Len:] {
		if z != 0 {
			t.Fatal("pin padding must be zero")
		}
	}
	return body
}

type clipResp struct {
	ID        string `json:"id"`
	Delivered int    `json:"delivered"`
}

func mustClip(t *testing.T, d *dev, env []byte) clipResp {
	t.Helper()
	r := d.clip(env)
	if r.code != 200 {
		t.Fatalf("POST clip: %d %s", r.code, r.body)
	}
	var cr clipResp
	r.json(t, &cr)
	return cr
}

func eventID(t *testing.T, ev sseEvent) string {
	t.Helper()
	var m struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal(ev.data, &m); err != nil || m.ID == "" {
		t.Fatalf("clip event without id: %s", ev.data)
	}
	return m.ID
}

// historyIDs returns the ids in GET history (newest first) and asserts that
// no entry is ephemeral or targeted.
func historyIDs(t *testing.T, d *dev) []string {
	t.Helper()
	r := d.get("history", "")
	if r.code != 200 {
		t.Fatalf("history: %d %s", r.code, r.body)
	}
	var h struct {
		Items []struct {
			ID        string `json:"id"`
			Ephemeral bool   `json:"ephemeral"`
			Target    string `json:"target_device_id"`
		} `json:"items"`
	}
	r.json(t, &h)
	ids := []string{}
	for _, it := range h.Items {
		if it.Ephemeral || it.Target != "" {
			t.Fatalf("history holds an ephemeral / targeted entry: %s", r.body)
		}
		ids = append(ids, it.ID)
	}
	return ids
}

func assertNotStored(t *testing.T, d *dev, id string) {
	t.Helper()
	for _, h := range historyIDs(t, d) {
		if h == id {
			t.Fatalf("PinSync envelope %s is in history", id)
		}
	}
	if r := d.get("history/"+id+"/raw", ""); r.code != 404 {
		t.Fatalf("history/%s/raw: %d %s (PinSync envelopes must not be retrievable)", id, r.code, r.body)
	}
}

func TestPinSyncDeliveredLiveNeverInHistory(t *testing.T) {
	for _, profile := range []string{"private", "public"} {
		t.Run(profile, func(t *testing.T) {
			e := newEnv(t, func(c *Config) {
				if profile == "public" { // public limits (history TTL, per-minute quota); rooms stay token-gated
					c.Profile, c.Limits = "public", profileLimits("public")
				}
			})
			owner, g := mustOwner(e)
			member := owner.mustEnroll(t)
			third := owner.mustEnroll(t)
			memberSSE, thirdSSE := member.events(t, "", ""), third.events(t, "", "")
			memberSSE.next(t, "ready")
			thirdSSE.next(t, "ready")

			// nothing stored yet
			if ids := historyIDs(t, owner); len(ids) != 0 {
				t.Fatalf("history not empty at start: %v", ids)
			}
			if r := owner.get("clip", ""); r.code != 204 {
				t.Fatalf("GET clip before any clip: %d", r.code)
			}

			// -------- broadcast PinSync digest: delivered live to every online peer
			digest := []byte(`{"v":1,"t":"digest","sc":{"c":{"n":0,"h":"47DEQpj8HBSa-_TImW-5JCeuQeRkm5NMpJWZG3hSuFU"}}}`)
			cr := mustClip(t, owner, owner.pinEnvelope(t, g, digest, 256, ""))
			if cr.Delivered != 2 {
				t.Fatalf("broadcast pin delivered to %d subscribers, want 2", cr.Delivered)
			}
			for name, sc := range map[string]*sseConn{"member": memberSSE, "third": thirdSSE} {
				ev := sc.next(t, "clip")
				if eventID(t, ev) != cr.ID {
					t.Fatalf("%s: clip event id mismatch", name)
				}
				if got := openPin(t, g, ev.data, "", 256); !bytes.Equal(got, digest) {
					t.Fatalf("%s: pin body %s", name, got)
				}
			}
			// …and stored nowhere
			assertNotStored(t, owner, cr.ID)
			assertNotStored(t, member, cr.ID)
			if r := member.get("clip", ""); r.code != 204 {
				t.Fatalf("GET clip after a PinSync envelope: %d %s (must stay 204)", r.code, r.body)
			}

			// -------- control: an ordinary shared clip DOES land in history in this env
			text := mustClip(t, owner, owner.envelope(t, g, "text", "", []byte("ordinary clip"), false, 0, ""))
			memberSSE.next(t, "clip")
			thirdSSE.next(t, "clip")
			if ids := historyIDs(t, member); len(ids) != 1 || ids[0] != text.ID {
				t.Fatalf("control clip not in history: %v", ids)
			}

			// -------- targeted PinSync delta: only the target gets it, still not stored
			delta := []byte(`{"v":1,"t":"delta","g":[],"i":[],"want":{"g":[],"i":[]},"more":false}`)
			tr := mustClip(t, owner, owner.pinEnvelope(t, g, delta, 256, member.id))
			if tr.Delivered != 1 {
				t.Fatalf("targeted pin delivered to %d, want 1", tr.Delivered)
			}
			if got := openPin(t, g, memberSSE.next(t, "clip").data, member.id, 256); !bytes.Equal(got, delta) {
				t.Fatalf("targeted pin body %s", got)
			}
			assertNotStored(t, member, tr.ID)
			assertNotStored(t, third, tr.ID)

			// member → owner direction works the same (owner is offline: delivered 0, still not stored)
			mr := mustClip(t, member, member.pinEnvelope(t, g, digest, 256, ""))
			if mr.Delivered != 1 { // third only; the sender is excluded, the owner has no stream
				t.Fatalf("member pin delivered to %d, want 1", mr.Delivered)
			}
			if got := openPin(t, g, thirdSSE.next(t, "clip").data, "", 256); !bytes.Equal(got, digest) {
				t.Fatalf("third: pin body %s", got)
			}
			assertNotStored(t, owner, mr.ID)

			// -------- a burst larger than the history ring must not evict real history
			burst := map[string]bool{cr.ID: true, tr.ID: true, mr.ID: true}
			n := e.cfg.Guard.MaxHistItems + 6
			for i := 0; i < n; i++ {
				body := []byte(fmt.Sprintf(`{"v":1,"t":"digest","sc":{"c":{"n":%d,"h":"47DEQpj8HBSa-_TImW-5JCeuQeRkm5NMpJWZG3hSuFU"}}}`, i))
				br := mustClip(t, owner, owner.pinEnvelope(t, g, body, 256, ""))
				burst[br.ID] = true
				if got := openPin(t, g, memberSSE.next(t, "clip").data, "", 256); !bytes.Equal(got, body) {
					t.Fatalf("burst %d: body %s", i, got)
				}
				thirdSSE.next(t, "clip")
			}
			if ids := historyIDs(t, third); len(ids) != 1 || ids[0] != text.ID {
				t.Fatalf("PinSync burst disturbed history: %v", ids)
			}
			if r := third.get("clip", ""); r.code != 200 {
				t.Fatalf("GET clip: %d", r.code)
			} else if _, raw, _ := openEnvelope(t, g, r.body); string(raw) != "ordinary clip" {
				t.Fatalf("GET clip returned %q, want the ordinary clip", raw)
			}

			// -------- a peer that connects later is never replayed PinSync traffic:
			// catch-up (other boot id → whole window) yields only the ordinary clip.
			late := owner.mustEnroll(t)
			lateSSE := late.events(t, "since=AAAAAAAA:0", "")
			lateSSE.next(t, "ready")
			marker := mustClip(t, owner, owner.envelope(t, g, "text", "", []byte("marker"), false, 0, ""))
			seen := []string{}
			for {
				ev := lateSSE.next(t, "clip")
				id := eventID(t, ev)
				if burst[id] {
					t.Fatalf("catch-up replayed PinSync envelope %s", id)
				}
				var env v3proto.Envelope
				if err := json.Unmarshal(ev.data, &env); err != nil || env.Ephemeral {
					t.Fatalf("catch-up delivered an ephemeral envelope: %s", ev.data)
				}
				seen = append(seen, id)
				if id == marker.ID {
					break
				}
			}
			if len(seen) != 2 || seen[0] != text.ID {
				t.Fatalf("late subscriber saw %v, want [ordinary clip, marker]", seen)
			}

			// -------- final sweep: none of the PinSync ids is retrievable by anyone
			final := historyIDs(t, late)
			if len(final) != 2 || final[0] != marker.ID || final[1] != text.ID {
				t.Fatalf("final history %v, want [marker, ordinary clip]", final)
			}
			for id := range burst {
				if r := late.get("history/"+id+"/raw", ""); r.code != 404 {
					t.Fatalf("history/%s/raw: %d", id, r.code)
				}
			}
		})
	}
}

// TestPinSyncEnvelopeIsOrdinaryV3 asserts the relay accepts the PinSync
// carriage through its unmodified §4.5 validation, and still refuses the two
// near-misses a client could produce by mistake.
func TestPinSyncEnvelopeIsOrdinaryV3(t *testing.T) {
	e := newEnv(t, func(c *Config) { c.Profile, c.Limits = "public", profileLimits("public") })
	if e.cfg.Limits.MaxTextBytes != 262144 {
		t.Fatalf("public max_text_bytes = %d", e.cfg.Limits.MaxTextBytes)
	}
	owner, g := mustOwner(e)
	owner.mustEnroll(t)
	body := []byte(`{"v":1,"t":"digest","sc":{"c":{"n":0,"h":"47DEQpj8HBSa-_TImW-5JCeuQeRkm5NMpJWZG3hSuFU"}}}`)

	mutate := func(fn func(map[string]any)) []byte {
		var m map[string]any
		if err := json.Unmarshal(owner.pinEnvelope(t, g, body, 256, ""), &m); err != nil {
			t.Fatal(err)
		}
		fn(m)
		return mustJSON(m)
	}
	// meta_kind "pin" does not exist on the wire: PinSync is meta_kind "text"
	if r := owner.clip(mutate(func(m map[string]any) { m["meta_kind"] = "pin" })); r.code != 400 || r.errCode() != "bad_request" {
		t.Fatalf("meta_kind pin: %d %s", r.code, r.body)
	}
	// no extra outer field may announce PinSync (S11)
	if r := owner.clip(mutate(func(m map[string]any) { m["pin"] = true })); r.code != 400 || r.errCode() != "unknown_field" {
		t.Fatalf("extra outer field: %d %s", r.code, r.body)
	}
	// ephemeral without a ttl is rejected, so a PinSync envelope always carries ttl_seconds (60)
	if r := owner.clip(mutate(func(m map[string]any) { m["ttl_seconds"] = 0 })); r.code != 400 {
		t.Fatalf("ephemeral ttl 0: %d %s", r.code, r.body)
	}
	// the largest PinSync message (180000 bytes, padded to the 256 KiB bucket)
	// fits the PUBLIC text limit: 262144 + 16 (GCM tag) ≤ max_text_bytes 262144
	// + ENVELOPE_OVERHEAD 4116
	big := bytes.Repeat([]byte("x"), 180000)
	if r := owner.clip(owner.pinEnvelope(t, g, big, 262144, "")); r.code != 200 {
		t.Fatalf("180000-byte PinSync message in the 256 KiB bucket: %d %s", r.code, r.body)
	}
	// the next bucket up (1 MiB) would not: PinSync never pads past 256 KiB
	if r := owner.clip(owner.pinEnvelope(t, g, big, 1048576, "")); r.code != 429 || r.errCode() != "quota" {
		t.Fatalf("1 MiB bucket on a public relay: %d %s", r.code, r.body)
	}
	if ids := historyIDs(t, owner); len(ids) != 0 {
		t.Fatalf("history: %v", ids)
	}
}
