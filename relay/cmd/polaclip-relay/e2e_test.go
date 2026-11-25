package main

import (
	"bytes"
	"crypto/ecdh"
	"crypto/rand"
	"encoding/json"
	"os"
	"testing"
	"time"

	"polaclip-relay/internal/v3proto"
)

type pairEvent struct {
	Sid   string          `json:"sid"`
	Step  string          `json:"step"`
	ReqID string          `json:"req_id"`
	Body  json.RawMessage `json:"body"`
}

// hostSession is the owner (H) side of one §7.3 session.
type hostSession struct {
	sid, eH  []byte
	priv     *ecdh.PrivateKey
	nH       []byte
	commit   []byte
	name     string
	platform string
	th, dh   []byte
	kSeal    []byte
	sas      string
}

type grantDoc struct {
	V             int                   `json:"v"`
	RoomID        string                `json:"room_id"`
	Relay         string                `json:"relay"`
	Hub           string                `json:"hub"`
	DeviceID      string                `json:"device_id"`
	DeviceSecret  string                `json:"device_secret"`
	KeyEpoch      uint32                `json:"key_epoch"`
	RosterRev     uint64                `json:"roster_rev"`
	GroupSecret   string                `json:"group_secret"`
	Roster        []v3proto.RosterEntry `json:"roster"`
	OwnerDeviceID string                `json:"owner_device_id"`
	IssuedAt      int64                 `json:"issued_at"`
}

// TestEndToEndV3 walks the whole v3 lifecycle on a private relay:
// room/init → invite pairing (ECDH + commit/reveal + 6-digit SAS + grant) →
// roster mailbox → E2EE text / image / OTP → lan_hint → atomic kick + epoch
// rotation → revoked device rejected across a relay restart (0600 state) →
// offline member mailbox rekey catch-up → leave.
func TestEndToEndV3(t *testing.T) {
	e := newEnv(t, nil)

	// -------- room/init (token mode: admin signature required)
	if _, _, r := newOwner(e, nil); r.code != 403 || r.errCode() != "admin_required" {
		t.Fatalf("init without admin sig: %d %s", r.code, r.body)
	}
	if _, _, r := newOwner(e, rnd(32)); r.code != 403 || r.errCode() != "admin_required" {
		t.Fatalf("init with wrong admin sig: %d %s", r.code, r.body)
	}
	owner, g1 := mustOwner(e)
	ownerSSE := owner.events(t, "", "")
	if ownerSSE.code != 200 {
		t.Fatalf("owner events: %d", ownerSSE.code)
	}
	var ready struct {
		Epoch      uint32 `json:"epoch"`
		RosterRev  uint64 `json:"roster_rev"`
		ServerTs   int64  `json:"server_ts"`
		InstanceID string `json:"instance_id"`
		Devices    []deviceView
	}
	_ = json.Unmarshal(ownerSSE.next(t, "ready").data, &ready)
	if ready.Epoch != 1 || ready.RosterRev != 1 || ready.ServerTs != e.clk.Now().Unix() || ready.InstanceID == "" || len(ready.Devices) != 1 {
		t.Fatalf("ready: %+v", ready)
	}

	// -------- invite pairing through the relay slot (§7, §10.1)
	invite := rnd(32)
	sid := v3proto.B64u(rnd(16))
	slotTok := v3proto.SlotToken(invite)
	if r := e.pairDo("POST", owner.room, sid, "commit", "", newJoiner(invite, sid).commitBody(), v3proto.B64u(slotTok)); r.code != 404 {
		t.Fatalf("commit with window closed: %d", r.code)
	}
	if r := owner.ownerPost("pair/slots", map[string]any{"sid": sid, "slot_token_hash": v3proto.SlotTokenHash(slotTok), "expires_in": 120}); r.code != 201 {
		t.Fatalf("open slot: %d %s", r.code, r.body)
	}
	j := newJoiner(invite, sid)
	if r := e.pairDo("POST", owner.room, sid, "commit", "", j.commitBody(), ""); r.code != 404 {
		t.Fatalf("commit without slot token: %d", r.code)
	}
	if r := e.pairDo("POST", owner.room, sid, "commit", "", j.commitBody(), v3proto.B64u(v3proto.SlotToken(rnd(32)))); r.code != 404 {
		t.Fatalf("commit with wrong slot token: %d", r.code)
	}

	sasCh := make(chan string, 1)
	grantCh := make(chan resp, 1)
	errCh := make(chan string, 4)
	go func() { // J: the new device
		r := e.pairDo("POST", owner.room, sid, "commit", "", j.commitBody(), j.slot)
		if r.code != 200 {
			errCh <- "commit: " + string(r.body)
			return
		}
		var cr struct {
			SessionID string `json:"session_id"`
			EH        string `json:"EH"`
			NH        string `json:"nH"`
			ExpiresIn int    `json:"expires_in"`
		}
		_ = json.Unmarshal(r.body, &cr)
		sidB, _ := v3proto.DecodeB64u(cr.SessionID, 16)
		EH, _ := v3proto.DecodeB64u(cr.EH, 65)
		nH, _ := v3proto.DecodeB64u(cr.NH, 16)
		_, dh, err := v3proto.DH(j.priv, EH)
		if err != nil {
			errCh <- "dh"
			return
		}
		EJ := j.priv.PublicKey().Bytes()
		th := v3proto.Transcript(sidB, EH, nH, EJ, j.nJ, j.name, j.plat, "invite")
		ks, kc := v3proto.PairKeys(th, dh, j.token)
		r = e.pairDo("POST", owner.room, sid, "reveal", "", mustJSON(map[string]string{"session_id": cr.SessionID,
			"EJ": v3proto.B64u(EJ), "nJ": v3proto.B64u(j.nJ), "proof_J": v3proto.B64u(v3proto.ProofJ(kc, th))}), j.slot)
		var rv struct {
			Status string `json:"status"`
			ProofH string `json:"proof_H"`
		}
		_ = json.Unmarshal(r.body, &rv)
		ph, _ := v3proto.DecodeB64u(rv.ProofH, 32)
		if r.code != 202 || rv.Status != "awaiting_confirmation" || !v3proto.Equal(ph, v3proto.ProofH(kc, th)) {
			errCh <- "reveal / proof_H: " + string(r.body)
			return
		}
		j.th, j.dh, j.kSeal, j.sessionID = th, dh, ks, sidB
		j.sas = v3proto.SAS(th, dh)
		sasCh <- j.sas // the user reads it off J's screen and types it on H
		grantCh <- e.pairDo("GET", owner.room, sid, "wait", "session_id="+cr.SessionID, nil, j.slot)
	}()

	// H: the owner answers the forwarded steps.
	var hs hostSession
	var member *dev
	var grant grantDoc
	respond := func(pe pairEvent, status int, body any) {
		if r := owner.ownerPost("pair/"+sid+"/respond", map[string]any{"req_id": pe.ReqID, "status": status, "body": body}); r.code != 200 {
			t.Fatalf("respond: %d %s", r.code, r.body)
		}
	}
	for step := 0; step < 3; step++ {
		var pe pairEvent
		select {
		case msg := <-errCh:
			t.Fatal(msg)
		default:
		}
		_ = json.Unmarshal(ownerSSE.next(t, "pair").data, &pe)
		switch pe.Step {
		case "commit":
			var cb struct{ Commit, Name, Platform, Mode string }
			_ = json.Unmarshal(pe.Body, &cb)
			hs.priv, _ = ecdh.P256().GenerateKey(rand.Reader)
			hs.sid, hs.nH, hs.name, hs.platform = rnd(16), rnd(16), cb.Name, cb.Platform
			hs.commit, _ = v3proto.DecodeB64u(cb.Commit, 32)
			respond(pe, 200, map[string]any{"session_id": v3proto.B64u(hs.sid), "EH": v3proto.B64u(hs.priv.PublicKey().Bytes()),
				"nH": v3proto.B64u(hs.nH), "expires_in": 30})
		case "reveal":
			var rb struct {
				SessionID string `json:"session_id"`
				EJ        string `json:"EJ"`
				NJ        string `json:"nJ"`
				ProofJ    string `json:"proof_J"`
			}
			_ = json.Unmarshal(pe.Body, &rb)
			EJ, _ := v3proto.DecodeB64u(rb.EJ, 65)
			nJ, _ := v3proto.DecodeB64u(rb.NJ, 16)
			if !v3proto.Equal(v3proto.PairCommit(EJ, nJ), hs.commit) {
				t.Fatal("commit mismatch")
			}
			_, dh, _ := v3proto.DH(hs.priv, EJ)
			th := v3proto.Transcript(hs.sid, hs.priv.PublicKey().Bytes(), hs.nH, EJ, nJ, hs.name, hs.platform, "invite")
			ks, kc := v3proto.PairKeys(th, dh, invite)
			pj, _ := v3proto.DecodeB64u(rb.ProofJ, 32)
			if !v3proto.Equal(pj, v3proto.ProofJ(kc, th)) {
				t.Fatal("proof_J rejected")
			}
			hs.th, hs.dh, hs.kSeal, hs.sas = th, dh, ks, v3proto.SAS(th, dh)
			respond(pe, 202, map[string]any{"status": "awaiting_confirmation", "proof_H": v3proto.B64u(v3proto.ProofH(kc, th))})
		case "wait":
			var typed string
			select {
			case typed = <-sasCh:
			case msg := <-errCh:
				t.Fatal(msg)
			}
			if len(typed) != 6 || !v3proto.Equal([]byte(typed), []byte(hs.sas)) {
				t.Fatalf("SAS mismatch: typed %s host %s", typed, hs.sas)
			}
			// §6.3 enroll, then the encrypted grant.
			member = newDev(e, owner.room)
			if r := owner.ownerPost("devices/enroll", map[string]string{"device_id": member.id,
				"relay_auth_key": v3proto.B64u(member.keys.RelayAuth), "created_at": "2026-11-25T08:00:00Z"}); r.code != 201 {
				t.Fatalf("enroll: %d %s", r.code, r.body)
			}
			grant = grantDoc{V: 3, RoomID: owner.room, Relay: "https://relay.example.com", DeviceID: member.id,
				DeviceSecret: v3proto.B64u(member.secret), KeyEpoch: 1, RosterRev: 2, GroupSecret: v3proto.B64u(g1.secret),
				Roster:        []v3proto.RosterEntry{{DeviceID: owner.id, Name: "Owner Mac", Platform: "macos", Role: "owner"}, {DeviceID: member.id, Name: hs.name, Platform: hs.platform, Role: "member"}},
				OwnerDeviceID: owner.id, IssuedAt: e.clk.Now().Unix()}
			n := rnd(12)
			sealed, _ := v3proto.SealGrant(hs.kSeal, hs.th, n, mustJSON(grant))
			respond(pe, 200, map[string]string{"nonce": v3proto.B64u(n), "sealed": v3proto.B64u(sealed)})
		default:
			t.Fatalf("unexpected step %q", pe.Step)
		}
	}
	gr := <-grantCh
	if gr.code != 200 {
		t.Fatalf("wait: %d %s", gr.code, gr.body)
	}
	var sealed struct{ Nonce, Sealed string }
	gr.json(t, &sealed)
	n, _ := v3proto.DecodeB64u(sealed.Nonce, 12)
	ct, _ := v3proto.DecodeB64u(sealed.Sealed, -1)
	pt, err := v3proto.OpenGrant(j.kSeal, j.th, n, ct)
	if err != nil {
		t.Fatal("J cannot open grant")
	}
	var got grantDoc
	_ = json.Unmarshal(pt, &got)
	var raw map[string]any
	_ = json.Unmarshal(pt, &raw)
	if _, bad := raw["owner_secret"]; bad || got.DeviceID != member.id || got.OwnerDeviceID != owner.id {
		t.Fatalf("grant: %s", pt)
	}
	if r := owner.e.do("DELETE", owner.api("pair/slots/"+sid), "", nil, owner.ownerCreds(), nil); r.code != 200 {
		t.Fatalf("close slot: %d", r.code)
	}
	if r := e.pairDo("POST", owner.room, sid, "commit", "", newJoiner(invite, sid).commitBody(), j.slot); r.code != 404 {
		t.Fatalf("commit after close: %d", r.code)
	}

	// The joiner rebuilds its credentials purely from the grant.
	ds, _ := v3proto.DecodeB64u(got.DeviceSecret, 32)
	if k, _ := v3proto.DeriveDeviceKeys(got.RoomID, got.DeviceID, ds); !bytes.Equal(k.RelayAuth, member.keys.RelayAuth) {
		t.Fatal("grant device_secret does not derive the enrolled relay_auth_key")
	}
	if r := member.get("devices", ""); r.code != 200 {
		t.Fatalf("member devices: %d", r.code)
	}

	// -------- roster mailbox (§6.5): only owner may publish; coverage enforced
	rosterPlain := mustJSON(map[string]any{"v": 3, "kind": "roster", "key_epoch": 1, "roster_rev": 2, "roster": grant.Roster,
		"issued_by": owner.id, "ts": e.clk.Now().Unix()})
	rm := v3proto.MailboxMsg{V: 3, Kind: "roster", RoomID: owner.room, DeviceID: member.id, KeyEpoch: 1, RosterRev: 2}
	_ = rm.Seal(member.keys.Wrap, rnd(12), rosterPlain)
	if r := member.ownerPostAs(owner, "mailbox", map[string]any{"messages": []any{rm}}); r.code != 403 {
		t.Fatalf("member publishing roster: %d", r.code)
	}
	if r := owner.ownerPost("mailbox", map[string]any{"messages": []any{}}); r.code != 409 {
		t.Fatalf("empty roster batch: %d", r.code)
	}
	if r := owner.ownerPost("mailbox", map[string]any{"messages": []any{rm}}); r.code != 200 {
		t.Fatalf("roster post: %d %s", r.code, r.body)
	}
	if r := owner.ownerPost("mailbox", map[string]any{"messages": []any{rm}}); r.code != 409 {
		t.Fatalf("roster_rev must increase: %d", r.code)
	}
	{
		var mb struct{ Messages []v3proto.MailboxMsg }
		r := member.get("mailbox", "")
		r.json(t, &mb)
		if r.code != 200 || len(mb.Messages) != 1 {
			t.Fatalf("member mailbox: %d %s", r.code, r.body)
		}
		p, err := mb.Messages[0].Open(member.keys.Wrap)
		if err != nil {
			t.Fatal("open roster")
		}
		if _, err := v3proto.CheckMailboxPlain(&mb.Messages[0], p, owner.id, member.id); err != nil {
			t.Fatal(err)
		}
	}

	// -------- E2EE clips + LAN hint
	lanURL := "http://192.168.1.20:8766"
	hint, _ := v3proto.SealLanHint(g1.keys.Content, owner.room, 1, member.id, lanURL, rnd(12))
	memberSSE := member.events(t, "", hint)
	member.instance = v3proto.B64u(rnd(8))
	memberSSE.next(t, "ready")
	{
		var dl []deviceView
		r := owner.get("devices", "")
		r.json(t, &dl)
		found := false
		for _, d := range dl {
			if d.DeviceID == member.id && d.Online {
				u, err := v3proto.OpenLanHint(g1.keys.Content, owner.room, 1, member.id, d.LanHint)
				found = err == nil && u == lanURL
			}
		}
		if !found {
			t.Fatalf("owner could not decrypt member lan_hint: %s", r.body)
		}
	}
	text := []byte("hello polaclip")
	r := owner.clip(owner.envelope(t, g1, "text", "", text, false, 0, ""))
	if r.code != 200 {
		t.Fatalf("text clip: %d %s", r.code, r.body)
	}
	var cr struct {
		ID        string `json:"id"`
		Delivered int    `json:"delivered"`
	}
	r.json(t, &cr)
	if cr.Delivered != 1 {
		t.Fatalf("delivered %d", cr.Delivered)
	}
	if h, raw, _ := openEnvelope(t, g1, memberSSE.next(t, "clip").data); h.Kind != "text" || !bytes.Equal(raw, text) {
		t.Fatal("text round trip")
	}
	png := []byte("\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR")
	if r := owner.clip(owner.envelope(t, g1, "image", "image/png", png, false, 0, member.id)); r.code != 200 {
		t.Fatalf("image clip: %d %s", r.code, r.body)
	}
	if h, raw, env := openEnvelope(t, g1, memberSSE.next(t, "clip").data); h.Mime != "image/png" || !bytes.Equal(raw, png) || env.TargetDeviceID != member.id {
		t.Fatal("image round trip")
	}
	if r := owner.clip(owner.envelope(t, g1, "otp", "", []byte("482916"), true, 60, "")); r.code != 200 {
		t.Fatalf("otp clip: %d %s", r.code, r.body)
	}
	if h, raw, env := openEnvelope(t, g1, memberSSE.next(t, "clip").data); h.Kind != "otp" || string(raw) != "482916" || !env.Ephemeral || env.TTLSeconds != 60 {
		t.Fatal("otp round trip")
	}
	// member → owner, and history holds only the shared non-ephemeral one
	if r := member.clip(member.envelope(t, g1, "text", "", []byte("from pixel"), false, 0, "")); r.code != 200 {
		t.Fatalf("member clip: %d %s", r.code, r.body)
	}
	if _, raw, _ := openEnvelope(t, g1, ownerSSE.next(t, "clip").data); string(raw) != "from pixel" {
		t.Fatal("member → owner")
	}
	var hist struct{ Items []map[string]any }
	r = owner.get("history", "")
	r.json(t, &hist)
	if len(hist.Items) != 2 {
		t.Fatalf("history must hold 2 shared clips (no targeted / ephemeral), got %s", r.body)
	}
	for _, it := range hist.Items {
		if _, has := it["ciphertext"]; has {
			t.Fatal("history must omit ciphertext")
		}
	}
	r = owner.get("history/"+cr.ID+"/raw", "")
	if r.code != 200 || r.hdr.Get("Content-Type") != "application/json" {
		t.Fatalf("raw: %d %s", r.code, r.hdr.Get("Content-Type"))
	}
	if _, raw, _ := openEnvelope(t, g1, r.body); !bytes.Equal(raw, text) {
		t.Fatal("raw envelope")
	}
	if r := owner.get("clip", ""); r.code != 200 {
		t.Fatalf("GET clip %d", r.code)
	}

	// -------- third device; then the owner kicks it (§6.4)
	third := owner.mustEnroll(t)
	thirdSSE := third.events(t, "", "")
	thirdSSE.next(t, "ready")
	memberSSE.cancel() // member goes offline before the kick
	memberSSE.waitClosed(t)

	g2 := newGroup(t, owner.room, rnd(32), 2)
	rekey := func(to *dev, rev uint64) v3proto.MailboxMsg {
		roster := []v3proto.RosterEntry{{DeviceID: owner.id, Name: "Owner Mac", Platform: "macos", Role: "owner"}, {DeviceID: member.id, Name: "Test Pixel", Platform: "android", Role: "member"}}
		p := mustJSON(map[string]any{"v": 3, "kind": "rekey", "key_epoch": 2, "roster_rev": rev, "group_secret": v3proto.B64u(g2.secret),
			"roster": roster, "issued_by": owner.id, "ts": e.clk.Now().Unix()})
		m := v3proto.MailboxMsg{V: 3, Kind: "rekey", RoomID: owner.room, DeviceID: to.id, KeyEpoch: 2, RosterRev: rev}
		_ = m.Seal(to.keys.Wrap, rnd(12), p)
		return m
	}
	kick := func(c *dev, target string, next uint32, mb []v3proto.MailboxMsg) resp {
		return c.ownerPost("devices/kick", map[string]any{"device_id": target, "next_epoch": next, "mailbox": mb})
	}
	if r := kick(owner, owner.id, 2, []v3proto.MailboxMsg{rekey(member, 3)}); r.code != 409 || r.errCode() != "owner_cannot_be_kicked" {
		t.Fatalf("kick owner: %d %s", r.code, r.body)
	}
	if r := kick(owner, third.id, 2, nil); r.code != 409 {
		t.Fatalf("kick without rekey: %d %s", r.code, r.body)
	}
	if r := kick(owner, third.id, 3, []v3proto.MailboxMsg{rekey(member, 3)}); r.code != 409 {
		t.Fatalf("kick skipping an epoch: %d", r.code)
	}
	if r := kick(owner, third.id, 2, []v3proto.MailboxMsg{rekey(third, 3)}); r.code != 409 {
		t.Fatalf("kick with rekey to the kicked device: %d", r.code)
	}
	if r := member.e.do("POST", member.api("devices/kick"), "", mustJSON(map[string]any{"device_id": third.id, "next_epoch": 2,
		"mailbox": []v3proto.MailboxMsg{rekey(member, 3)}}), &v3proto.ClientCreds{DeviceID: member.id, DevKey: member.keys.RelayAuth, OwnerKey: rnd(32)}, nil); r.code != 403 {
		t.Fatalf("member kicking: %d", r.code)
	}
	r = kick(owner, third.id, 2, []v3proto.MailboxMsg{rekey(member, 3)})
	if r.code != 200 || string(r.body) != `{"epoch":2,"kicked":1}` {
		t.Fatalf("kick: %d %s", r.code, r.body)
	}
	var rv struct{ Reason, DeviceID string }
	_ = json.Unmarshal(thirdSSE.next(t, "revoked").data, &rv)
	if rv.Reason != "kicked" {
		t.Fatalf("revoked event %+v", rv)
	}
	thirdSSE.waitClosed(t)
	if r := third.get("devices", ""); r.code != 403 || r.errCode() != "revoked" {
		t.Fatalf("kicked device: %d %s", r.code, r.body)
	}
	if r := owner.clip(owner.envelope(t, g1, "text", "", []byte("old epoch"), false, 0, "")); r.code != 409 || r.errCode() != "stale_epoch" {
		t.Fatalf("stale epoch clip: %d %s", r.code, r.body)
	}
	if r := owner.ownerPost("devices/enroll", map[string]string{"device_id": third.id, "relay_auth_key": v3proto.B64u(third.keys.RelayAuth),
		"created_at": "x"}); r.code != 409 {
		t.Fatalf("re-enroll revoked id: %d", r.code)
	}

	// -------- relay restart: registry, revocation and mailbox survive; history does not
	st, err := os.Stat(e.cfg.StateFile)
	if err != nil || st.Mode().Perm() != 0o600 {
		t.Fatalf("state file mode: %v %v", st.Mode(), err)
	}
	stateBytes, _ := os.ReadFile(e.cfg.StateFile)
	if bytes.Contains(stateBytes, []byte("hello polaclip")) || bytes.Contains(stateBytes, []byte("ciphertext\":\""+v3proto.B64u(text))) {
		t.Fatal("state file must not contain clip content")
	}
	e.restart()
	if r := third.get("devices", ""); r.code != 403 || r.errCode() != "revoked" {
		t.Fatalf("kicked device after restart: %d %s", r.code, r.body)
	}
	var h2 struct{ Items []any }
	if r := owner.get("history", ""); r.code != 200 {
		t.Fatalf("history after restart: %d", r.code)
	} else if r.json(t, &h2); len(h2.Items) != 0 {
		t.Fatal("history must start empty after restart")
	}

	// -------- offline member catches up: mailbox first, then epoch-2 traffic
	memberSSE = member.events(t, "", "")
	var rd struct{ Epoch uint32 }
	_ = json.Unmarshal(memberSSE.next(t, "ready").data, &rd)
	if rd.Epoch != 2 {
		t.Fatalf("ready.epoch after kick = %d", rd.Epoch)
	}
	var mb struct{ Messages []v3proto.MailboxMsg }
	r = member.get("mailbox", "")
	r.json(t, &mb)
	if r.code != 200 || len(mb.Messages) != 1 || mb.Messages[0].Kind != "rekey" {
		t.Fatalf("member mailbox after kick: %d %s", r.code, r.body)
	}
	p, err := mb.Messages[0].Open(member.keys.Wrap)
	if err != nil {
		t.Fatal("member cannot open rekey")
	}
	plain, err := v3proto.CheckMailboxPlain(&mb.Messages[0], p, owner.id, member.id)
	if err != nil {
		t.Fatal(err)
	}
	gs, _ := v3proto.DecodeB64u(plain.GroupSecret, 32)
	gm := newGroup(t, owner.room, gs, plain.KeyEpoch)
	if !bytes.Equal(gm.keys.Content, g2.keys.Content) {
		t.Fatal("rekey content key")
	}
	if _, err := mb.Messages[0].Open(third.keys.Wrap); err == nil {
		t.Fatal("kicked device opened the member's rekey")
	}
	ownerSSE = owner.events(t, "", "")
	ownerSSE.next(t, "ready")
	if r := member.clip(member.envelope(t, gm, "text", "", []byte("epoch two"), false, 0, "")); r.code != 200 {
		t.Fatalf("epoch-2 clip: %d %s", r.code, r.body)
	}
	if _, raw, env := openEnvelope(t, g2, ownerSSE.next(t, "clip").data); string(raw) != "epoch two" || env.KeyEpoch != 2 {
		t.Fatal("epoch-2 round trip")
	}
	if r := member.post("mailbox/ack", map[string]any{"key_epoch": 2, "roster_rev": 3}); r.code != 200 {
		t.Fatalf("ack: %d %s", r.code, r.body)
	}
	if r := member.get("mailbox", ""); !bytes.Contains(r.body, []byte(`"messages":[]`)) {
		t.Fatalf("mailbox after ack: %s", r.body)
	}

	// -------- leave (§6.6)
	if r := owner.post("devices/leave", map[string]any{}); r.code != 409 || r.errCode() != "owner_cannot_leave" {
		t.Fatalf("owner leave: %d %s", r.code, r.body)
	}
	if r := member.post("devices/leave", map[string]any{}); r.code != 200 {
		t.Fatalf("member leave: %d %s", r.code, r.body)
	}
	var left struct{ Left string }
	_ = json.Unmarshal(ownerSSE.next(t, "devices").data, &left)
	if left.Left != member.id {
		t.Fatalf("devices.left = %q", left.Left)
	}
	if r := member.get("devices", ""); r.code != 403 {
		t.Fatalf("left device: %d", r.code)
	}
	// Owner rotates after a leave (POST /epoch); coverage: no members remain,
	// so the owner addresses the rekey to itself.
	self := v3proto.MailboxMsg{V: 3, Kind: "rekey", RoomID: owner.room, DeviceID: owner.id, KeyEpoch: 3, RosterRev: 4}
	_ = self.Seal(owner.keys.Wrap, rnd(12), []byte(`{"v":3}`))
	if r := owner.ownerPost("epoch", map[string]any{"next_epoch": 3, "mailbox": []v3proto.MailboxMsg{self}}); r.code != 200 {
		t.Fatalf("epoch: %d %s", r.code, r.body)
	}
}

// ownerPostAs signs with d's device key but claims owner auth with o's key.
func (d *dev) ownerPostAs(o *dev, p string, v any) resp {
	return d.e.do("POST", d.api(p), "", mustJSON(v), &v3proto.ClientCreds{DeviceID: d.id, DevKey: d.keys.RelayAuth, OwnerKey: o.ownerKey}, nil)
}

// TestPairQuota: per-slot invite commits ≤ 3 (abandoned ones count), owner offline → 503.
func TestPairQuota(t *testing.T) {
	e := newEnv(t, nil)
	owner, _ := mustOwner(e)
	invite := rnd(32)
	sid := v3proto.B64u(rnd(16))
	tok := v3proto.B64u(v3proto.SlotToken(invite))
	if r := owner.ownerPost("pair/slots", map[string]any{"sid": sid, "slot_token_hash": v3proto.SlotTokenHash(v3proto.SlotToken(invite)), "expires_in": 120}); r.code != 201 {
		t.Fatal(r.code)
	}
	if r := e.pairDo("POST", owner.room, sid, "commit", "", newJoiner(invite, sid).commitBody(), tok); r.code != 503 {
		t.Fatalf("owner offline: %d %s", r.code, r.body)
	}
	sse := owner.events(t, "", "")
	done := make(chan bool)
	go func() { // owner answers every commit, never confirms: abandoned sessions
		for i := 0; i < 3; i++ {
			var pe pairEvent
			_ = json.Unmarshal(sse.next(t, "pair").data, &pe)
			owner.ownerPost("pair/"+sid+"/respond", map[string]any{"req_id": pe.ReqID, "status": 200,
				"body": map[string]any{"session_id": v3proto.B64u(rnd(16)), "EH": "x", "nH": "y", "expires_in": 30}})
		}
		done <- true
	}()
	for i := 0; i < 3; i++ {
		if r := e.pairDo("POST", owner.room, sid, "commit", "", newJoiner(invite, sid).commitBody(), tok); r.code != 200 {
			t.Fatalf("commit %d: %d %s", i+1, r.code, r.body)
		}
	}
	<-done
	if r := e.pairDo("POST", owner.room, sid, "commit", "", newJoiner(invite, sid).commitBody(), tok); r.code != 429 || r.errCode() != "pair_quota" {
		t.Fatalf("4th commit: %d %s", r.code, r.body)
	}
	lan := mustJSON(map[string]any{"v": 3, "commit": v3proto.B64u(rnd(32)), "name": "x", "platform": "ios", "mode": "lan"})
	if r := e.pairDo("POST", owner.room, sid, "commit", "", lan, tok); r.code != 400 && r.code != 429 {
		t.Fatalf("lan mode on relay: %d", r.code)
	}
	e.clk.Advance(121 * time.Second)
	if r := e.pairDo("POST", owner.room, sid, "commit", "", newJoiner(invite, sid).commitBody(), tok); r.code != 404 {
		t.Fatalf("expired window: %d", r.code)
	}
}
