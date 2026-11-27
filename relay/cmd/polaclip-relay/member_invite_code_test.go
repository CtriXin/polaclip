package main

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"

	"polaclip-relay/internal/v3proto"
)

func TestShortPairCodeLifecycleAndRateLimit(t *testing.T) {
	e := newEnv(t, nil)
	owner, _ := mustOwner(e)

	sid := v3proto.B64u(rnd(16))
	invite := rnd(32)
	slotTok := v3proto.SlotToken(invite)
	uri := "polaclip://v3/pair?v=3&via=relay&room=" + owner.room + "&sid=" + sid + "&it=" + v3proto.B64u(invite) + "&exp=9999999999&name=Host"

	r := owner.ownerPost("pair/slots", map[string]any{
		"sid":             sid,
		"slot_token_hash": v3proto.SlotTokenHash(slotTok),
		"expires_in":      120,
		"pair_uri":        uri,
	})
	if r.code != 201 {
		t.Fatalf("open slot with pair_uri: %d %s", r.code, r.body)
	}
	var openResp struct {
		ShortCode string `json:"short_code"`
	}
	if err := json.Unmarshal(r.body, &openResp); err != nil {
		t.Fatalf("decode open resp: %v", err)
	}
	if len(openResp.ShortCode) != 9 || openResp.ShortCode[4] != '-' {
		t.Fatalf("expected XXXX-XXXX short_code, got %q", openResp.ShortCode)
	}

	// Lookup works with dashed, lowercase, or bare 8-char code.
	for _, probe := range []string{openResp.ShortCode, strings.ToLower(strings.ReplaceAll(openResp.ShortCode, "-", ""))} {
		res := e.do("GET", "/api/pair/code/"+probe, "", nil, nil, nil)
		if res.code != 200 {
			t.Fatalf("lookup %q: %d %s", probe, res.code, res.body)
		}
		var out struct {
			PairURI string `json:"pair_uri"`
		}
		if err := json.Unmarshal(res.body, &out); err != nil || out.PairURI != uri {
			t.Fatalf("lookup %q mismatch: %+v %v", probe, out, err)
		}
	}

	// Closing the slot immediately invalidates the short code.
	if r := owner.e.do("DELETE", owner.api("pair/slots/"+sid), "", nil, owner.ownerCreds(), nil); r.code != 200 {
		t.Fatalf("close slot: %d %s", r.code, r.body)
	}
	if res := e.do("GET", "/api/pair/code/"+openResp.ShortCode, "", nil, nil, nil); res.code != 404 {
		t.Fatalf("closed short code should return 404, got %d", res.code)
	}

	// Rate limit protects against brute-force guessing (10/min/IP; 3 already used above).
	hit429 := false
	for i := 0; i < 12; i++ {
		res := e.do("GET", "/api/pair/code/AAAA-BBBB", "", nil, nil, nil)
		if res.code == 429 {
			hit429 = true
			break
		}
	}
	if !hit429 {
		t.Fatalf("expected 429 rate_limited on repeated short code lookups")
	}
}

func TestMemberCanInviteWhileOwnerOffline(t *testing.T) {
	e := newEnv(t, nil)
	owner, _ := mustOwner(e)
	member := owner.mustEnroll(t)

	// Owner is NOT connected to SSE (completely offline).
	// Member connects to SSE and opens a member pairing slot with a short code.
	mSSE := member.events(t, "", "")
	defer mSSE.cancel()
	waitEvent := func(want string) sseEvent {
		t.Helper()
		deadline := time.After(3 * time.Second)
		for {
			select {
			case ev := <-mSSE.events:
				if ev.name == want {
					return ev
				}
			case <-deadline:
				t.Fatalf("timed out waiting for SSE event %q", want)
			}
		}
	}
	_ = waitEvent("ready")

	sid := v3proto.B64u(rnd(16))
	invite := rnd(32)
	slotTok := v3proto.SlotToken(invite)
	uri := "polaclip://v3/pair?v=3&via=relay&room=" + member.room + "&sid=" + sid + "&it=" + v3proto.B64u(invite) + "&exp=9999999999&name=Member"

	r := member.post("pair/member/slots", map[string]any{
		"sid":             sid,
		"slot_token_hash": v3proto.SlotTokenHash(slotTok),
		"expires_in":      120,
		"pair_uri":        uri,
	})
	if r.code != 201 {
		t.Fatalf("member open slot: %d %s", r.code, r.body)
	}

	// Joiner sends commit -> forwarded to member's SSE even though owner is offline!
	commitDone := make(chan int, 1)
	go func() {
		body := mustJSON(map[string]any{
			"v": 3, "commit": v3proto.B64u(rnd(32)), "name": "OfficePC", "platform": "windows", "mode": "invite",
		})
		req, _ := http.NewRequest("POST", e.hs.URL+member.api("pair/"+sid+"/commit"), strings.NewReader(string(body)))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set(v3proto.HdrSlotToken, v3proto.B64u(slotTok))
		res, err := e.hs.Client().Do(req)
		if err != nil {
			commitDone <- 0
			return
		}
		defer res.Body.Close()
		commitDone <- res.StatusCode
	}()

	ev := waitEvent("pair")
	var pairEv struct {
		Sid   string `json:"sid"`
		Step  string `json:"step"`
		ReqID string `json:"req_id"`
	}
	if err := json.Unmarshal(ev.data, &pairEv); err != nil {
		t.Fatalf("decode pair event: %v", err)
	}
	if pairEv.Step != "commit" || pairEv.Sid != sid {
		t.Fatalf("unexpected pair event: %+v", pairEv)
	}

	// Member responds to the commit without needing owner_sig.
	resp := member.post("pair/"+sid+"/respond", map[string]any{
		"req_id": pairEv.ReqID,
		"status": 200,
		"body":   map[string]any{"session_id": v3proto.B64u(rnd(16)), "EH": v3proto.B64u(rnd(65)), "nH": v3proto.B64u(rnd(16)), "expires_in": 30},
	})
	if resp.code != 200 {
		t.Fatalf("member pair respond: %d %s", resp.code, resp.body)
	}
	select {
	case code := <-commitDone:
		if code != 200 {
			t.Fatalf("joiner commit status: %d", code)
		}
	case <-time.After(3 * time.Second):
		t.Fatalf("joiner commit timed out")
	}

	// Member enrolls the new 3rd device via devices/member-enroll while owner is offline!
	thirdID := rndHex()
	thirdSecret := rnd(32)
	thirdKeys, _ := v3proto.DeriveDeviceKeys(member.room, thirdID, thirdSecret)
	enr := member.post("devices/member-enroll", map[string]any{
		"device_id":      thirdID,
		"relay_auth_key": v3proto.B64u(thirdKeys.RelayAuth),
		"created_at":     e.clk.Now().UTC().Format(time.RFC3339),
	})
	if enr.code != 201 {
		t.Fatalf("member enroll: %d %s", enr.code, enr.body)
	}

	// Member closes its slot cleanly.
	if cl := member.e.do("DELETE", member.api("pair/member/slots/"+sid), "", nil, member.creds(), nil); cl.code != 200 {
		t.Fatalf("member close slot: %d %s", cl.code, cl.body)
	}

	// Verify 3rd device is now an active member in the room.
	devs := member.get("devices", "")
	if devs.code != 200 || !strings.Contains(string(devs.body), thirdID) {
		t.Fatalf("devices missing enrolled 3rd peer: %d %s", devs.code, devs.body)
	}
}
