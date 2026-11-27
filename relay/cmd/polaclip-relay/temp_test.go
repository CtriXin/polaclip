package main

import (
	"bufio"
	"context"
	"encoding/json"
	"net/http"
	"os"
	"strings"
	"testing"
	"time"

	"polaclip-relay/internal/v3proto"
)

func tempPub() string {
	b := rnd(65)
	b[0] = 4
	return v3proto.B64u(b)
}

func tempCreate(t *testing.T, e *env, ttl int) map[string]any {
	t.Helper()
	r := e.do(http.MethodPost, "/api/temp/create", "", mustJSON(map[string]any{
		"ttl_seconds": ttl, "host_name": "Host", "host_platform": "macos", "host_pub": tempPub(),
	}), nil, nil)
	if r.code != 200 {
		t.Fatalf("create: %d %s", r.code, r.body)
	}
	var out map[string]any
	r.json(t, &out)
	return out
}

func tempHeaders(v map[string]any) map[string]string {
	return map[string]string{"X-Pola-Temp-Member": v["member_id"].(string), "X-Pola-Temp-Token": v["token"].(string)}
}

func TestTempCreateJoinAuthAndCiphertextClip(t *testing.T) {
	e := publicEnv(t, nil)
	host := tempCreate(t, e, 1800)
	code := host["code"].(string)
	join := e.do(http.MethodPost, "/api/temp/code/"+code+"/join", "", mustJSON(map[string]any{
		"name": "Joiner", "platform": "windows", "pub": tempPub(),
	}), nil, nil)
	if join.code != 200 {
		t.Fatalf("join: %d %s", join.code, join.body)
	}
	var member map[string]any
	join.json(t, &member)
	sid := host["session_id"].(string)
	clip := e.do(http.MethodPost, "/api/temp/"+sid+"/clip", "", mustJSON(map[string]any{
		"v": 1, "meta_kind": "text", "nonce": v3proto.B64u(rnd(12)), "ciphertext": v3proto.B64u([]byte("blind ciphertext")),
	}), nil, tempHeaders(host))
	if clip.code != 200 {
		t.Fatalf("clip: %d %s", clip.code, clip.body)
	}
	var stored map[string]any
	clip.json(t, &stored)
	if stored["delivered"].(float64) != 0 {
		t.Fatalf("clip delivered without subscriber: %v", stored)
	}
	e.s.mu.Lock()
	sess := e.s.tempSessions[sid]
	if sess == nil || len(sess.recentClips) != 1 || sess.recentClips[0].ciphertext != v3proto.B64u([]byte("blind ciphertext")) {
		e.s.mu.Unlock()
		t.Fatalf("ciphertext was not retained in RAM only")
	}
	e.s.mu.Unlock()
	unauth := e.do(http.MethodPost, "/api/temp/"+sid+"/close", "", mustJSON(map[string]any{}), nil,
		map[string]string{"X-Pola-Temp-Member": member["member_id"].(string), "X-Pola-Temp-Token": "wrong"})
	if unauth.code != 401 {
		t.Fatalf("wrong token: %d %s", unauth.code, unauth.body)
	}
}

func TestTempSSEReadyClipAndClose(t *testing.T) {
	e := publicEnv(t, nil)
	host := tempCreate(t, e, 1800)
	join := e.do(http.MethodPost, "/api/temp/code/"+host["code"].(string)+"/join", "", mustJSON(map[string]any{
		"name": "Joiner", "platform": "windows", "pub": tempPub(),
	}), nil, nil)
	var member map[string]any
	join.json(t, &member)
	sid := host["session_id"].(string)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, e.hs.URL+"/api/temp/"+sid+"/events", nil)
	if err != nil {
		t.Fatal(err)
	}
	for k, v := range tempHeaders(host) {
		req.Header.Set(k, v)
	}
	resp, err := e.hs.Client().Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	reader := bufio.NewReader(resp.Body)
	var lines []string
	for len(lines) < 2 {
		line, err := reader.ReadString('\n')
		if err != nil {
			t.Fatal(err)
		}
		if strings.HasPrefix(line, "event: ") || strings.HasPrefix(line, "data: ") {
			lines = append(lines, strings.TrimSpace(line))
		}
	}
	if !strings.HasPrefix(lines[0], "event: ready") || !strings.HasPrefix(lines[1], "data: ") {
		t.Fatalf("unexpected ready SSE: %v", lines)
	}
	clip := e.do(http.MethodPost, "/api/temp/"+sid+"/clip", "", mustJSON(map[string]any{
		"v": 1, "meta_kind": "text", "nonce": v3proto.B64u(rnd(12)), "ciphertext": v3proto.B64u([]byte("encrypted")),
	}), nil, tempHeaders(member))
	if clip.code != 200 {
		t.Fatalf("member clip: %d %s", clip.code, clip.body)
	}
	closeResp := e.do(http.MethodPost, "/api/temp/"+sid+"/close", "", mustJSON(map[string]any{}), nil, tempHeaders(host))
	if closeResp.code != 200 {
		t.Fatalf("close: %d %s", closeResp.code, closeResp.body)
	}
}

func TestTempTTLQuotaAndPersistenceIsolation(t *testing.T) {
	e := publicEnv(t, func(c *Config) { c.StateFile = t.TempDir() + "/state.json" })
	host := tempCreate(t, e, 1)
	if host["ttl_seconds"].(float64) != 300 {
		t.Fatalf("ttl clamp: %v", host["ttl_seconds"])
	}
	for i := 0; i < 9; i++ {
		if out := tempCreate(t, e, 1800); out["session_id"] == nil {
			t.Fatal("missing session")
		}
	}
	r := e.do(http.MethodPost, "/api/temp/create", "", mustJSON(map[string]any{
		"ttl_seconds": 1800, "host_name": "Host", "host_platform": "macos", "host_pub": tempPub(),
	}), nil, nil)
	if r.code != 429 {
		t.Fatalf("create quota: %d %s", r.code, r.body)
	}
	e.clk.Advance(3601 * time.Second)
	e.s.gc()
	if r := e.do(http.MethodPost, "/api/temp/"+host["session_id"].(string)+"/join", "", mustJSON(map[string]any{
		"name": "late", "platform": "macos",
	}), nil, nil); r.code != 404 {
		t.Fatalf("expired room: %d %s", r.code, r.body)
	}
	e.restart()
	if len(e.s.tempSessions) != 0 {
		t.Fatalf("temp sessions persisted across restart")
	}
	var state map[string]any
	b, err := os.ReadFile(e.cfg.StateFile)
	if err == nil && json.Unmarshal(b, &state) == nil {
		if strings.Contains(string(b), "temp_session") {
			t.Fatal("state.json contains temp session data")
		}
	}
}
