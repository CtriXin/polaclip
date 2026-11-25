package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

const (
	roomA = "room-A-0123456789abcdef"
	roomB = "room-B-0123456789abcdef"
	tokA  = "token-A-0123456789abcdef"
	tokB  = "token-B-0123456789abcdef"
)

// ------------------------------------------------------------------ helpers

func newTest(t *testing.T, mut func(*limits)) (*server, *httptest.Server) {
	t.Helper()
	lim := defaultLimits()
	if mut != nil {
		mut(&lim)
	}
	s := newServer(lim)
	s.pingEvery = 100 * time.Millisecond
	ts := httptest.NewServer(s.handler())
	t.Cleanup(func() {
		s.closeAll()
		ts.CloseClientConnections()
		ts.Close()
	})
	return s, ts
}

func do(t *testing.T, ts *httptest.Server, method, path, token, body string, hdr map[string]string) (*http.Response, string) {
	t.Helper()
	var rd io.Reader
	if body != "" {
		rd = strings.NewReader(body)
	}
	req, err := http.NewRequest(method, ts.URL+path, rd)
	if err != nil {
		t.Fatal(err)
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	for k, v := range hdr {
		req.Header.Set(k, v)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("%s %s: %v", method, path, err)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	return resp, string(b)
}

func postJSON(t *testing.T, ts *httptest.Server, room, token, body string) (int, map[string]any) {
	t.Helper()
	resp, out := do(t, ts, "POST", "/r/"+room+"/api/clip", token, body, map[string]string{"Content-Type": "application/json"})
	var m map[string]any
	_ = json.Unmarshal([]byte(out), &m)
	return resp.StatusCode, m
}

func mustJSON(t *testing.T, s string) map[string]any {
	t.Helper()
	var m map[string]any
	if err := json.Unmarshal([]byte(s), &m); err != nil {
		t.Fatalf("bad json %q: %v", s, err)
	}
	return m
}

type sseEvent struct{ name, data string }

type sseClient struct {
	resp   *http.Response
	events chan sseEvent
}

func connectSSE(t *testing.T, ts *httptest.Server, room, token, query string) *sseClient {
	t.Helper()
	req, _ := http.NewRequest("GET", ts.URL+"/r/"+room+"/api/events?"+query, nil)
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != 200 {
		b, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		t.Fatalf("sse status %d: %s", resp.StatusCode, b)
	}
	c := &sseClient{resp: resp, events: make(chan sseEvent, 256)}
	go func() {
		defer close(c.events)
		sc := bufio.NewScanner(resp.Body)
		sc.Buffer(make([]byte, 1<<20), 64<<20)
		var name, data string
		for sc.Scan() {
			line := sc.Text()
			switch {
			case line == "":
				if name != "" {
					c.events <- sseEvent{name, data}
				}
				name, data = "", ""
			case strings.HasPrefix(line, ": "):
				c.events <- sseEvent{":ping", ""}
			case strings.HasPrefix(line, "event: "):
				name = line[7:]
			case strings.HasPrefix(line, "data: "):
				data = line[6:]
			}
		}
	}()
	t.Cleanup(func() { resp.Body.Close() })
	return c
}

// next returns the next non-ping event, or fails.
func (c *sseClient) next(t *testing.T) sseEvent {
	t.Helper()
	deadline := time.After(3 * time.Second)
	for {
		select {
		case ev, ok := <-c.events:
			if !ok {
				t.Fatal("sse stream closed")
			}
			if ev.name == ":ping" {
				continue
			}
			return ev
		case <-deadline:
			t.Fatal("timed out waiting for sse event")
		}
	}
}

func (c *sseClient) expect(t *testing.T, name string) map[string]any {
	t.Helper()
	ev := c.next(t)
	if ev.name != name {
		t.Fatalf("want event %q, got %q (%s)", name, ev.name, ev.data)
	}
	return mustJSON(t, ev.data)
}

// skipData drains events until one named `name` shows up and returns its raw data.
func (c *sseClient) skipData(t *testing.T, name string) string {
	t.Helper()
	for i := 0; i < 20; i++ {
		ev := c.next(t)
		if ev.name == name {
			return ev.data
		}
	}
	t.Fatalf("event %q never arrived", name)
	return ""
}

// skipTo drains events until one named `name` shows up.
func (c *sseClient) skipTo(t *testing.T, name string) map[string]any {
	t.Helper()
	for i := 0; i < 20; i++ {
		ev := c.next(t)
		if ev.name == name {
			return mustJSON(t, ev.data)
		}
	}
	t.Fatalf("event %q never arrived", name)
	return nil
}

// quiet asserts no non-ping event arrives within d.
func (c *sseClient) quiet(t *testing.T, d time.Duration) {
	t.Helper()
	deadline := time.After(d)
	for {
		select {
		case ev, ok := <-c.events:
			if !ok {
				t.Fatal("stream closed unexpectedly")
			}
			if ev.name != ":ping" && ev.name != "devices" {
				t.Fatalf("unexpected event %q: %s", ev.name, ev.data)
			}
		case <-deadline:
			return
		}
	}
}

func (c *sseClient) waitClosed(t *testing.T) {
	t.Helper()
	deadline := time.After(3 * time.Second)
	for {
		select {
		case _, ok := <-c.events:
			if !ok {
				return
			}
		case <-deadline:
			t.Fatal("stream was not closed")
		}
	}
}

// trackBody records whether the handler ever touched the body.
type trackBody struct{ read atomic.Bool }

func (b *trackBody) Read(p []byte) (int, error) { b.read.Store(true); return 0, io.EOF }
func (b *trackBody) Close() error               { return nil }

func direct(s *server, method, path, token string, cl int64) (*httptest.ResponseRecorder, *trackBody) {
	tb := &trackBody{}
	r := httptest.NewRequest(method, path, tb)
	r.ContentLength = cl
	if token != "" {
		r.Header.Set("Authorization", "Bearer "+token)
	}
	rec := httptest.NewRecorder()
	s.handler().ServeHTTP(rec, r)
	return rec, tb
}

// ------------------------------------------------------------------ tests

func TestGlobalHealth(t *testing.T) {
	_, ts := newTest(t, nil)
	resp, body := do(t, ts, "GET", "/api/health", "", "", nil)
	if resp.StatusCode != 200 {
		t.Fatalf("status %d", resp.StatusCode)
	}
	want := `{"ok":true,"service":"polaclip-relay","protocol":"v2.1","features":["rooms","e2ee","lan_signal","target_device_id","ephemeral","kick"]}`
	if body != want {
		t.Fatalf("health body\n got %s\nwant %s", body, want)
	}
}

func TestRoomIDValidationAndRouting(t *testing.T) {
	s, ts := newTest(t, nil)
	for _, id := range []string{"short", "has.dot-0123456789abcdef", "has space 0123456789abc", strings.Repeat("a", 65), "bad%2F0123456789abcdef"} {
		resp, _ := do(t, ts, "GET", "/r/"+id+"/api/health", tokA, "", nil)
		if resp.StatusCode != 400 {
			t.Errorf("room id %q: status %d, want 400", id, resp.StatusCode)
		}
	}
	for _, id := range []string{strings.Repeat("a", 16), strings.Repeat("0f", 32), "A_b-C_d-E_f-G_h-I"} {
		resp, _ := do(t, ts, "GET", "/r/"+id+"/api/health", tokA, "", nil)
		if resp.StatusCode != 200 {
			t.Errorf("room id %q: status %d, want 200", id, resp.StatusCode)
		}
	}
	// Unknown routes 404 / wrong methods 405 without provisioning anything.
	before, _, _ := s.stats()
	resp, _ := do(t, ts, "GET", "/r/"+roomB+"/api/nope", tokB, "", nil)
	if resp.StatusCode != 404 {
		t.Errorf("unknown route: %d", resp.StatusCode)
	}
	resp, _ = do(t, ts, "DELETE", "/r/"+roomB+"/api/clip", tokB, "", nil)
	if resp.StatusCode != 405 {
		t.Errorf("wrong method: %d", resp.StatusCode)
	}
	if after, _, _ := s.stats(); after != before {
		t.Errorf("404/405 must not provision rooms (%d -> %d)", before, after)
	}
}

func TestAutoProvisionAndCrossRoomIsolation(t *testing.T) {
	s, ts := newTest(t, nil)

	// Missing token and weak token never create a room.
	resp, _ := do(t, ts, "GET", "/r/"+roomA+"/api/health", "", "", nil)
	if resp.StatusCode != 401 {
		t.Fatalf("no token: %d", resp.StatusCode)
	}
	resp, _ = do(t, ts, "GET", "/r/"+roomA+"/api/health", "short-token", "", nil)
	if resp.StatusCode != 401 {
		t.Fatalf("weak token: %d", resp.StatusCode)
	}
	if n, _, _ := s.stats(); n != 0 {
		t.Fatalf("rooms provisioned with bad tokens: %d", n)
	}

	// First strong token provisions; its hash (not the token) is stored.
	resp, body := do(t, ts, "GET", "/r/"+roomA+"/api/health", tokA, "", nil)
	if resp.StatusCode != 200 || body != `{"ok":true}` {
		t.Fatalf("provision: %d %s", resp.StatusCode, body)
	}
	if n, _, _ := s.stats(); n != 1 {
		t.Fatalf("rooms = %d", n)
	}
	// Provision B with its own token; A's token must now be rejected on B and vice versa.
	if resp, _ = do(t, ts, "GET", "/r/"+roomB+"/api/health", tokB, "", nil); resp.StatusCode != 200 {
		t.Fatalf("provision B: %d", resp.StatusCode)
	}
	if resp, _ = do(t, ts, "GET", "/r/"+roomB+"/api/health", tokA, "", nil); resp.StatusCode != 401 {
		t.Fatalf("room A token on room B: %d, want 401", resp.StatusCode)
	}
	if resp, _ = do(t, ts, "GET", "/r/"+roomA+"/api/health", tokB, "", nil); resp.StatusCode != 401 {
		t.Fatalf("room B token on room A: %d, want 401", resp.StatusCode)
	}

	// Wrong token is refused BEFORE the body is read (and before CL checks).
	for _, cl := range []int64{5, 1 << 20, 64 << 20, -1} {
		rec, tb := direct(s, "POST", "/r/"+roomB+"/api/clip", tokA, cl)
		if rec.Code != 401 {
			t.Errorf("cross-room POST cl=%d: %d, want 401", cl, rec.Code)
		}
		if tb.read.Load() {
			t.Errorf("cross-room POST cl=%d: body was read before auth", cl)
		}
	}

	// Data written in A is invisible from B.
	if code, _ := postJSON(t, ts, roomA, tokA, `{"text":"secret-of-A","device":"a"}`); code != 200 {
		t.Fatalf("post A: %d", code)
	}
	_, hist := do(t, ts, "GET", "/r/"+roomB+"/api/history", tokB, "", nil)
	if hist != "[]" {
		t.Fatalf("room B history leaks A: %s", hist)
	}
	_, hist = do(t, ts, "GET", "/r/"+roomA+"/api/history", tokA, "", nil)
	if !strings.Contains(hist, "secret-of-A") {
		t.Fatalf("room A history lost item: %s", hist)
	}
	// A subscriber of B never sees A's traffic.
	sb := connectSSE(t, ts, roomB, tokB, "device=b&device_id=dev-b")
	sb.expect(t, "ready")
	postJSON(t, ts, roomA, tokA, `{"text":"another-A","device":"a"}`)
	sb.quiet(t, 250*time.Millisecond)

	// Alternate token transports: X-Token, ?token=, lowercase bearer.
	if resp, _ = do(t, ts, "GET", "/r/"+roomA+"/api/health", "", "", map[string]string{"X-Token": tokA}); resp.StatusCode != 200 {
		t.Errorf("X-Token: %d", resp.StatusCode)
	}
	if resp, _ = do(t, ts, "GET", "/r/"+roomA+"/api/health?token="+tokA, "", "", nil); resp.StatusCode != 200 {
		t.Errorf("?token=: %d", resp.StatusCode)
	}
	if resp, _ = do(t, ts, "GET", "/r/"+roomA+"/api/health", "", "", map[string]string{"Authorization": "bearer " + tokA}); resp.StatusCode != 200 {
		t.Errorf("lowercase bearer: %d", resp.StatusCode)
	}
	if resp, _ = do(t, ts, "GET", "/r/"+roomA+"/api/health?token="+tokB, "", "", nil); resp.StatusCode != 401 {
		t.Errorf("wrong ?token=: %d", resp.StatusCode)
	}
}

func TestContentLengthEnforcement(t *testing.T) {
	s, ts := newTest(t, nil)
	// Provision.
	do(t, ts, "GET", "/r/"+roomA+"/api/health", tokA, "", nil)

	cases := []struct {
		cl   int64
		want int
	}{
		{-1, 400},
		{-1234, 400},
		{16<<20 + 1, 413},
		{1 << 40, 413},
	}
	for _, c := range cases {
		rec, tb := direct(s, "POST", "/r/"+roomA+"/api/clip", tokA, c.cl)
		if rec.Code != c.want {
			t.Errorf("cl=%d: status %d, want %d", c.cl, rec.Code, c.want)
		}
		if tb.read.Load() {
			t.Errorf("cl=%d: body read despite invalid length", c.cl)
		}
	}
	// Exactly 16 MiB passes the length gate (it then fails parsing: all zero bytes, not JSON -> text).
	big := strings.Repeat("a", 16<<20)
	resp, body := do(t, ts, "POST", "/r/"+roomA+"/api/clip", tokA, big, nil)
	if resp.StatusCode != 200 {
		t.Fatalf("16MiB body: %d %s", resp.StatusCode, body)
	}
	// Empty body is a 400 (nothing to relay), not a crash.
	if resp, _ = do(t, ts, "POST", "/r/"+roomA+"/api/clip", tokA, "", nil); resp.StatusCode != 400 {
		t.Errorf("empty body: %d", resp.StatusCode)
	}

	// Garbage Content-Length headers over a real socket are answered 400.
	for _, cl := range []string{"abc", "-5", "1 2", "99999999999999999999999"} {
		conn, err := net.Dial("tcp", strings.TrimPrefix(ts.URL, "http://"))
		if err != nil {
			t.Fatal(err)
		}
		fmt.Fprintf(conn, "POST /r/%s/api/clip HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer %s\r\nContent-Length: %s\r\n\r\nhello", roomA, tokA, cl)
		conn.SetReadDeadline(time.Now().Add(2 * time.Second))
		line, _ := bufio.NewReader(conn).ReadString('\n')
		conn.Close()
		if !strings.Contains(line, " 400 ") {
			t.Errorf("Content-Length %q: %q, want 400", cl, strings.TrimSpace(line))
		}
	}
}

func TestTextRoundTripHistoryAndDuplicate(t *testing.T) {
	_, ts := newTest(t, nil)
	sb := connectSSE(t, ts, roomA, tokA, "device=win&device_id=dev-win&platform=windows")
	sb.expect(t, "ready")

	code, m := postJSON(t, ts, roomA, tokA, `{"text":"hello relay","device":"mac","device_id":"dev-mac","platform":"macos"}`)
	if code != 200 || m["duplicate"] != false || m["id"] != float64(1) || m["delivered"] != float64(1) {
		t.Fatalf("post: %d %v", code, m)
	}
	ev := sb.skipTo(t, "clip")
	if ev["text"] != "hello relay" || ev["kind"] != "text" || ev["device_id"] != "dev-mac" || ev["platform"] != "macos" || ev["id"] != float64(1) {
		t.Fatalf("clip event: %v", ev)
	}
	if ev["hash"] == "" || ev["created_at"] == "" || ev["size_bytes"] != float64(11) {
		t.Fatalf("clip meta: %v", ev)
	}
	// Same payload again -> duplicate, not delivered again.
	if _, m = postJSON(t, ts, roomA, tokA, `{"text":"hello relay","device":"mac","device_id":"dev-mac"}`); m["duplicate"] != true {
		t.Fatalf("expected duplicate: %v", m)
	}
	// Plain-text POST (non-JSON) + headers.
	resp, _ := do(t, ts, "POST", "/r/"+roomA+"/api/clip", tokA, "plain body", map[string]string{"X-Device": "phone", "X-Device-Id": "dev-ph", "X-Platform": "android"})
	if resp.StatusCode != 200 {
		t.Fatal(resp.StatusCode)
	}
	// Image via JSON.
	img := []byte{0x89, 'P', 'N', 'G', 1, 2, 3}
	b64 := "iVBORw=="
	_ = img
	if code, _ = postJSON(t, ts, roomA, tokA, `{"kind":"image","data_base64":"`+b64+`","mime":"image/png","device":"mac"}`); code != 200 {
		t.Fatalf("image post %d", code)
	}
	_, hist := do(t, ts, "GET", "/r/"+roomA+"/api/history", tokA, "", nil)
	var items []map[string]any
	if err := json.Unmarshal([]byte(hist), &items); err != nil || len(items) != 3 {
		t.Fatalf("history: %v %s", err, hist)
	}
	if items[0]["kind"] != "image" || items[0]["data_base64"] != nil || items[2]["text"] != "hello relay" {
		t.Fatalf("history order/meta: %s", hist)
	}
	// Raw by id (image) and latest (/clip).
	resp, body := do(t, ts, "GET", "/r/"+roomA+"/api/history/3/raw", tokA, "", nil)
	if resp.StatusCode != 200 || resp.Header.Get("Content-Type") != "image/png" || resp.Header.Get("X-Clip-Kind") != "image" || len(body) != 4 {
		t.Fatalf("raw image: %d %v %d", resp.StatusCode, resp.Header, len(body))
	}
	resp, body = do(t, ts, "GET", "/r/"+roomA+"/api/history/2/raw", tokA, "", nil)
	if body != "plain body" || !strings.HasPrefix(resp.Header.Get("Content-Type"), "text/plain") || resp.Header.Get("Content-Security-Policy") == "" {
		t.Fatalf("raw text: %q %v", body, resp.Header)
	}
	if resp, _ = do(t, ts, "GET", "/r/"+roomA+"/api/history/99/raw", tokA, "", nil); resp.StatusCode != 404 {
		t.Fatalf("missing raw: %d", resp.StatusCode)
	}
	_, latest := do(t, ts, "GET", "/r/"+roomA+"/api/clip", tokA, "", nil)
	lm := mustJSON(t, latest)
	if lm["kind"] != "image" || lm["data_base64"] != b64 {
		t.Fatalf("latest clip should inline image: %v", lm)
	}
	// Empty room -> 204.
	if resp, _ = do(t, ts, "GET", "/r/"+roomB+"/api/clip", tokB, "", nil); resp.StatusCode != 204 {
		t.Fatalf("empty latest: %d", resp.StatusCode)
	}
}

func TestLanURLSignaling(t *testing.T) {
	_, ts := newTest(t, nil)
	a := connectSSE(t, ts, roomA, tokA, "device=mac&device_id=dev-mac&platform=macos&lan_url=http://192.168.50.10:8766")
	ready := a.expect(t, "ready")
	devs := ready["devices"].([]any)
	if len(devs) != 1 || devs[0].(map[string]any)["lan_url"] != "http://192.168.50.10:8766" {
		t.Fatalf("A ready devices: %v", ready)
	}

	// B signals through the X-Lan-Url header (with a trailing slash that gets normalised).
	req, _ := http.NewRequest("GET", ts.URL+"/r/"+roomA+"/api/events?device=pc&device_id=dev-pc&platform=windows", nil)
	req.Header.Set("Authorization", "Bearer "+tokA)
	req.Header.Set("X-Lan-Url", "http://100.101.102.103:8766/")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { resp.Body.Close() })
	br := bufio.NewReader(resp.Body)
	var readyLine string
	for readyLine == "" {
		l, err := br.ReadString('\n')
		if err != nil {
			t.Fatal(err)
		}
		if strings.HasPrefix(l, "data: ") {
			readyLine = strings.TrimPrefix(l, "data: ")
		}
	}
	bReady := mustJSON(t, readyLine)
	if bReady["clients"] != float64(2) {
		t.Fatalf("B ready: %v", bReady)
	}
	// A is pushed an updated `devices` event carrying B's lan_url.
	a.skipData(t, "devices")
	found := false
	for i := 0; i < 5 && !found; i++ {
		_, body := do(t, ts, "GET", "/r/"+roomA+"/api/devices", tokA, "", nil)
		var list []map[string]any
		if err := json.Unmarshal([]byte(body), &list); err != nil {
			t.Fatal(err)
		}
		if len(list) == 2 {
			byID := map[string]map[string]any{}
			for _, x := range list {
				byID[x["id"].(string)] = x
			}
			if byID["dev-mac"]["lan_url"] != "http://192.168.50.10:8766" || byID["dev-pc"]["lan_url"] != "http://100.101.102.103:8766" {
				t.Fatalf("/devices lan_url: %s", body)
			}
			found = true
		} else {
			time.Sleep(50 * time.Millisecond)
		}
	}
	if !found {
		t.Fatal("expected 2 devices")
	}

	// Unsafe / public / credentialed lan_urls are dropped, the device itself still connects.
	for _, bad := range []string{"http://8.8.8.8:80", "http://user:pw@192.168.1.5:80", "javascript:alert(1)", "http://example.com", "ftp://192.168.1.2", "http://192.168.1.2:99999"} {
		id := "bad-" + fmt.Sprint(len(bad))
		c := connectSSE(t, ts, roomA, tokA, "device=x&device_id="+id+"&lan_url="+bad)
		c.expect(t, "ready")
	}
	_, body := do(t, ts, "GET", "/r/"+roomA+"/api/devices", tokA, "", nil)
	if strings.Contains(body, "8.8.8.8") || strings.Contains(body, "example.com") || strings.Contains(body, "user:pw") || strings.Contains(body, "javascript") || strings.Contains(body, "ftp:") {
		t.Fatalf("unsafe lan_url leaked: %s", body)
	}

	// Same device_id from two connections is listed once.
	connectSSE(t, ts, roomA, tokA, "device=mac&device_id=dev-mac&lan_url=http://192.168.50.10:8766").expect(t, "ready")
	_, body = do(t, ts, "GET", "/r/"+roomA+"/api/devices", tokA, "", nil)
	if n := strings.Count(body, `"id":"dev-mac"`); n != 1 {
		t.Fatalf("dev-mac listed %d times: %s", n, body)
	}
}

func TestSanitizeLanURL(t *testing.T) {
	ok := map[string]string{
		"http://192.168.0.2:8766":    "http://192.168.0.2:8766",
		"http://10.1.2.3":            "http://10.1.2.3",
		"https://172.16.5.5:443/x?y": "https://172.16.5.5:443",
		"http://100.64.0.9:1":        "http://100.64.0.9:1",
		"http://169.254.1.1:80":      "http://169.254.1.1:80",
		"http://[fd00::1]:8766":      "http://[fd00::1]:8766",
		"http://mac.local:8766":      "http://mac.local:8766",
		"http://box.tail1234.ts.net": "http://box.tail1234.ts.net",
	}
	for in, want := range ok {
		if got := sanitizeLanURL(in); got != want {
			t.Errorf("sanitize(%q) = %q, want %q", in, got, want)
		}
	}
	for _, in := range []string{"", "http://1.1.1.1", "http://localhost:80", "http://example.com", "http://192.168.0.2:0", "http://192.168.0.2:70000", "//192.168.0.2", "http://.local", strings.Repeat("a", 300)} {
		if got := sanitizeLanURL(in); got != "" {
			t.Errorf("sanitize(%q) = %q, want empty", in, got)
		}
	}
}

func TestE2EEOpaqueRoundTrip(t *testing.T) {
	_, ts := newTest(t, nil)
	rx := connectSSE(t, ts, roomA, tokA, "device=pc&device_id=dev-pc")
	rx.expect(t, "ready")
	meta := connectSSE(t, ts, roomA, tokA, "device=watch&device_id=dev-watch&meta=1")
	meta.expect(t, "ready")

	const ciphertext = "Q2lwaGVydGV4dC1iYXNlNjQtYmxvYi8rPT0="
	env := `{"kind":"e2ee","alg":"aes-256-gcm","nonce":"bm9uY2UtMTIzNDU2","ciphertext":"` + ciphertext + `","meta_kind":"text","v":2,` +
		`"device":"mac","device_id":"dev-mac","platform":"macos","id":999,"hash":"forged","text":"PLAINTEXT-LEAK","x_custom":{"a":[1,2,{"b":null}]}}`
	code, m := postJSON(t, ts, roomA, tokA, env)
	if code != 200 || m["duplicate"] != false {
		t.Fatalf("post e2ee: %d %v", code, m)
	}

	ev := rx.skipTo(t, "clip")
	if ev["kind"] != "e2ee" || ev["alg"] != "aes-256-gcm" || ev["nonce"] != "bm9uY2UtMTIzNDU2" || ev["ciphertext"] != ciphertext || ev["meta_kind"] != "text" || ev["v"] != float64(2) {
		t.Fatalf("envelope mangled: %v", ev)
	}
	if got, _ := json.Marshal(ev["x_custom"]); string(got) != `{"a":[1,2,{"b":null}]}` {
		t.Fatalf("unknown fields must pass through untouched: %s", got)
	}
	if ev["id"] != float64(1) || ev["hash"] == "forged" || ev["device_id"] != "dev-mac" {
		t.Fatalf("relay must own id/hash: %v", ev)
	}
	if _, leaked := ev["text"]; leaked {
		t.Fatalf("plaintext field leaked through e2ee envelope: %v", ev)
	}

	// meta=1 subscriber gets the envelope WITHOUT ciphertext.
	mev := meta.skipTo(t, "clip")
	if _, has := mev["ciphertext"]; has || mev["kind"] != "e2ee" || mev["nonce"] != "bm9uY2UtMTIzNDU2" {
		t.Fatalf("meta frame: %v", mev)
	}

	// History lists metadata only; raw returns the full envelope.
	_, hist := do(t, ts, "GET", "/r/"+roomA+"/api/history", tokA, "", nil)
	if strings.Contains(hist, ciphertext) || strings.Contains(hist, "PLAINTEXT-LEAK") || !strings.Contains(hist, `"kind":"e2ee"`) {
		t.Fatalf("history: %s", hist)
	}
	resp, raw := do(t, ts, "GET", "/r/"+roomA+"/api/history/1/raw", tokA, "", nil)
	rm := mustJSON(t, raw)
	if resp.StatusCode != 200 || resp.Header.Get("Content-Type") != "application/json" || rm["ciphertext"] != ciphertext || rm["alg"] != "aes-256-gcm" {
		t.Fatalf("raw envelope: %d %s", resp.StatusCode, raw)
	}
	_, latest := do(t, ts, "GET", "/r/"+roomA+"/api/clip", tokA, "", nil)
	if lm := mustJSON(t, latest); lm["ciphertext"] != ciphertext {
		t.Fatalf("latest: %s", latest)
	}
	_, latestRaw := do(t, ts, "GET", "/r/"+roomA+"/api/clip?raw=1", tokA, "", nil)
	if mustJSON(t, latestRaw)["ciphertext"] != ciphertext {
		t.Fatalf("latest raw: %s", latestRaw)
	}

	// A malformed envelope is rejected, never stored.
	if code, _ = postJSON(t, ts, roomA, tokA, `{"kind":"e2ee","alg":"aes-256-gcm","nonce":"x"}`); code != 400 {
		t.Fatalf("envelope without ciphertext: %d", code)
	}
	if code, _ = postJSON(t, ts, roomA, tokA, `{"kind":"e2ee","ciphertext":""}`); code != 400 {
		t.Fatalf("empty ciphertext: %d", code)
	}
}

func TestTargetDeviceRouting(t *testing.T) {
	_, ts := newTest(t, nil)
	a := connectSSE(t, ts, roomA, tokA, "device=mac&device_id=dev-a")
	b := connectSSE(t, ts, roomA, tokA, "device=pc&device_id=dev-b")
	c := connectSSE(t, ts, roomA, tokA, "device=phone&device_id=dev-c")
	a.expect(t, "ready")
	b.expect(t, "ready")
	c.expect(t, "ready")

	// Plain-text clip with target_device_id (opaque e2ee, to prove routing works for it too).
	env := `{"kind":"e2ee","alg":"aes-256-gcm","nonce":"n","ciphertext":"c1","meta_kind":"text","device":"mac","device_id":"dev-a","target_device_id":"dev-b"}`
	if code, m := postJSON(t, ts, roomA, tokA, env); code != 200 || m["delivered"] != float64(1) {
		t.Fatalf("targeted post: %d %v", code, m)
	}
	got := b.skipTo(t, "clip")
	if got["target_device_id"] != "dev-b" || got["ciphertext"] != "c1" {
		t.Fatalf("target got: %v", got)
	}
	c.quiet(t, 250*time.Millisecond)
	a.quiet(t, 50*time.Millisecond)

	// target_device (by name) via header on a text clip.
	resp, _ := do(t, ts, "POST", "/r/"+roomA+"/api/clip", tokA, "for-phone", map[string]string{"X-Device": "mac", "X-Device-Id": "dev-a", "X-Target-Device": "phone"})
	if resp.StatusCode != 200 {
		t.Fatal(resp.StatusCode)
	}
	if got = c.skipTo(t, "clip"); got["text"] != "for-phone" || got["target_device"] != "phone" {
		t.Fatalf("by-name target: %v", got)
	}
	b.quiet(t, 250*time.Millisecond)

	// Targeted clips stay out of shared history and /clip.
	if _, hist := do(t, ts, "GET", "/r/"+roomA+"/api/history", tokA, "", nil); hist != "[]" {
		t.Fatalf("targeted clips leaked into shared history: %s", hist)
	}
	if resp, _ = do(t, ts, "GET", "/r/"+roomA+"/api/clip", tokA, "", nil); resp.StatusCode != 204 {
		t.Fatalf("targeted clip in /clip: %d", resp.StatusCode)
	}

	// Filtered catch-up: the target gets the newest clip addressed to it; others get nothing.
	postJSON(t, ts, roomA, tokA, `{"text":"for-b-again","device":"mac","device_id":"dev-a","target_device_id":"dev-b"}`)
	b2 := connectSSE(t, ts, roomA, tokA, "device=pc&device_id=dev-b&since=1")
	b2.expect(t, "ready")
	if got = b2.expect(t, "clip"); got["text"] != "for-b-again" {
		t.Fatalf("catch-up: %v", got)
	}
	c2 := connectSSE(t, ts, roomA, tokA, "device=phone2&device_id=dev-c2&since=1")
	c2.expect(t, "ready")
	c2.quiet(t, 250*time.Millisecond)
	// A device never receives a catch-up of what it sent itself.
	a2 := connectSSE(t, ts, roomA, tokA, "device=mac&device_id=dev-a&since=1")
	a2.expect(t, "ready")
	a2.quiet(t, 150*time.Millisecond)
}

func TestEphemeralAndOTPNeverStored(t *testing.T) {
	s, ts := newTest(t, nil)
	rx := connectSSE(t, ts, roomA, tokA, "device=pc&device_id=dev-pc")
	rx.expect(t, "ready")

	bodies := []string{
		`{"kind":"otp","text":"482916","device":"phone","device_id":"dev-ph"}`,
		`{"text":"temp-secret","ephemeral":true,"device":"phone","device_id":"dev-ph"}`,
		`{"text":"ttl-secret","ttl_seconds":30,"device":"phone","device_id":"dev-ph"}`,
		`{"kind":"e2ee","alg":"aes-256-gcm","nonce":"n","ciphertext":"otp-cipher","meta_kind":"otp","device":"phone","device_id":"dev-ph"}`,
		`{"kind":"e2ee","alg":"aes-256-gcm","nonce":"n","ciphertext":"eph-cipher","meta_kind":"text","ephemeral":true,"device":"phone","device_id":"dev-ph"}`,
		`{"kind":"image","data_base64":"iVBORw==","ephemeral":true,"device":"phone","device_id":"dev-ph"}`,
	}
	wantText := []string{"482916", "temp-secret", "ttl-secret", "", "", ""}
	for i, body := range bodies {
		code, m := postJSON(t, ts, roomA, tokA, body)
		if code != 200 || m["duplicate"] != false || m["delivered"] != float64(1) {
			t.Fatalf("post %d: %d %v", i, code, m)
		}
		ev := rx.skipTo(t, "clip")
		if ev["ephemeral"] != true || ev["ttl_seconds"] == nil {
			t.Fatalf("event %d should be flagged ephemeral with ttl: %v", i, ev)
		}
		if wantText[i] != "" && ev["text"] != wantText[i] {
			t.Fatalf("event %d text: %v", i, ev)
		}
	}
	// Even when identical, ephemeral clips are never de-duplicated away.
	if _, m := postJSON(t, ts, roomA, tokA, bodies[0]); m["duplicate"] != false {
		t.Fatalf("repeat OTP must still be delivered: %v", m)
	}
	rx.skipTo(t, "clip")

	if _, hist := do(t, ts, "GET", "/r/"+roomA+"/api/history", tokA, "", nil); hist != "[]" {
		t.Fatalf("ephemeral clips stored in history: %s", hist)
	}
	if resp, _ := do(t, ts, "GET", "/r/"+roomA+"/api/clip", tokA, "", nil); resp.StatusCode != 204 {
		t.Fatalf("ephemeral clip served by /clip: %d", resp.StatusCode)
	}
	for id := 1; id <= 8; id++ {
		if resp, _ := do(t, ts, "GET", fmt.Sprintf("/r/%s/api/history/%d/raw", roomA, id), tokA, "", nil); resp.StatusCode != 404 {
			t.Fatalf("ephemeral clip %d reachable through raw: %d", id, resp.StatusCode)
		}
	}
	if _, _, hb := s.stats(); hb != 0 {
		t.Fatalf("ephemeral clips left %d bytes in relay memory", hb)
	}
	// A late subscriber with since= never replays an OTP.
	late := connectSSE(t, ts, roomA, tokA, "device=tablet&device_id=dev-t&since=1")
	late.expect(t, "ready")
	late.quiet(t, 200*time.Millisecond)
	// Ephemeral clip to a target that is offline just evaporates.
	if _, m := postJSON(t, ts, roomA, tokA, `{"kind":"otp","text":"111","target_device_id":"nobody"}`); m["delivered"] != float64(0) {
		t.Fatalf("offline target: %v", m)
	}
}

func TestKickRevokesAndClosesStream(t *testing.T) {
	_, ts := newTest(t, nil)
	a := connectSSE(t, ts, roomA, tokA, "device=mac&device_id=dev-a")
	a.expect(t, "ready")
	b := connectSSE(t, ts, roomA, tokA, "device=pc&device_id=dev-b")
	b.expect(t, "ready")
	c := connectSSE(t, ts, roomA, tokA, "device=nameonly")
	c.expect(t, "ready")
	// Drain A until it sees all three devices.
	for {
		a.skipData(t, "devices")
		_, body := do(t, ts, "GET", "/r/"+roomA+"/api/devices", tokA, "", nil)
		if strings.Count(body, `"name"`) == 3 {
			break
		}
	}

	// Validation.
	if resp, _ := do(t, ts, "POST", "/r/"+roomA+"/api/devices/kick", tokA, `{}`, nil); resp.StatusCode != 400 {
		t.Fatalf("empty kick: %d", resp.StatusCode)
	}
	do(t, ts, "GET", "/r/"+roomB+"/api/health", tokB, "", nil) // room B exists with its own token
	if resp, _ := do(t, ts, "POST", "/r/"+roomB+"/api/devices/kick", tokA, `{"device_id":"dev-b"}`, nil); resp.StatusCode == 200 {
		t.Fatalf("kick through another room's token must fail")
	}

	// Kick by device_id.
	resp, body := do(t, ts, "POST", "/r/"+roomA+"/api/devices/kick", tokA, `{"device_id":"dev-b"}`, map[string]string{"Content-Type": "application/json"})
	if resp.StatusCode != 200 || mustJSON(t, body)["kicked"] != float64(1) {
		t.Fatalf("kick: %d %s", resp.StatusCode, body)
	}
	rev := b.skipTo(t, "revoked")
	if rev["reason"] != "kicked_by_host" || rev["device_id"] != "dev-b" {
		t.Fatalf("revoked payload: %v", rev)
	}
	b.waitClosed(t)

	// Others get the updated device list, without the kicked device.
	for {
		a.skipData(t, "devices")
		_, body := do(t, ts, "GET", "/r/"+roomA+"/api/devices", tokA, "", nil)
		if !strings.Contains(body, "dev-b") {
			break
		}
	}
	// Kick by name (device without an id), then kicking nobody reports 0.
	_, body = do(t, ts, "POST", "/r/"+roomA+"/api/devices/kick", tokA, `{"device":"nameonly"}`, nil)
	if mustJSON(t, body)["kicked"] != float64(1) {
		t.Fatalf("kick by name: %s", body)
	}
	c.skipTo(t, "revoked")
	c.waitClosed(t)
	_, body = do(t, ts, "POST", "/r/"+roomA+"/api/devices/kick", tokA, `{"device_id":"ghost"}`, nil)
	if mustJSON(t, body)["kicked"] != float64(0) {
		t.Fatalf("kick ghost: %s", body)
	}
	_, body = do(t, ts, "GET", "/r/"+roomA+"/api/devices", tokA, "", nil)
	if strings.Contains(body, "dev-b") || strings.Contains(body, "nameonly") || !strings.Contains(body, "dev-a") {
		t.Fatalf("devices after kick: %s", body)
	}
}

func TestIdleRoomGC(t *testing.T) {
	s, ts := newTest(t, nil)
	var mu sync.Mutex
	clock := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	s.now = func() time.Time { mu.Lock(); defer mu.Unlock(); return clock }
	advance := func(d time.Duration) { mu.Lock(); clock = clock.Add(d); mu.Unlock() }

	if code, _ := postJSON(t, ts, roomA, tokA, `{"text":"keep me for a while","device":"a"}`); code != 200 {
		t.Fatal(code)
	}
	do(t, ts, "GET", "/r/"+roomB+"/api/health", tokB, "", nil)
	if rooms, _, hb := s.stats(); rooms != 2 || hb == 0 {
		t.Fatalf("setup: rooms=%d bytes=%d", rooms, hb)
	}

	advance(23 * time.Hour)
	if n := s.gc(s.now()); n != 0 {
		t.Fatalf("gc removed %d rooms before 24h", n)
	}
	// Activity in B resets its clock; A stays idle.
	do(t, ts, "GET", "/r/"+roomB+"/api/health", tokB, "", nil)
	// A live subscriber pins its room.
	sa := connectSSE(t, ts, roomA, tokA, "device=a&device_id=dev-a")
	sa.expect(t, "ready")

	advance(2 * time.Hour)
	if n := s.gc(s.now()); n != 0 {
		t.Fatalf("gc removed %d rooms while A has a subscriber and B was active", n)
	}
	sa.resp.Body.Close()
	// Wait for the server to notice the disconnect (it then counts as activity).
	deadline := time.Now().Add(3 * time.Second)
	for {
		if _, subs, _ := s.stats(); subs == 0 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("subscriber not released")
		}
		time.Sleep(10 * time.Millisecond)
	}
	do(t, ts, "GET", "/r/"+roomB+"/api/health", tokB, "", nil) // B active again
	advance(23*time.Hour + 59*time.Minute)
	if n := s.gc(s.now()); n != 0 {
		t.Fatalf("gc removed %d rooms inside the 24h window", n)
	}
	advance(2 * time.Minute)
	if n := s.gc(s.now()); n != 2 {
		t.Fatalf("gc removed %d rooms, want 2", n)
	}
	if rooms, _, hb := s.stats(); rooms != 0 || hb != 0 {
		t.Fatalf("after gc: rooms=%d bytes=%d", rooms, hb)
	}
	// The id is free again: a new token can claim it, and old data is gone.
	if resp, _ := do(t, ts, "GET", "/r/"+roomA+"/api/health", tokB, "", nil); resp.StatusCode != 200 {
		t.Fatalf("re-provision after gc: %d", resp.StatusCode)
	}
	if _, hist := do(t, ts, "GET", "/r/"+roomA+"/api/history", tokB, "", nil); hist != "[]" {
		t.Fatalf("history survived gc: %s", hist)
	}
	if resp, _ := do(t, ts, "GET", "/r/"+roomA+"/api/health", tokA, "", nil); resp.StatusCode != 401 {
		t.Fatalf("old token still accepted after gc: %d", resp.StatusCode)
	}
}

func TestGuardrails(t *testing.T) {
	t.Run("max rooms", func(t *testing.T) {
		_, ts := newTest(t, func(l *limits) { l.MaxRooms = 2 })
		for i, want := range []int{200, 200, 503} {
			room := fmt.Sprintf("capacity-room-%02d-abcdef", i)
			if resp, _ := do(t, ts, "GET", "/r/"+room+"/api/health", tokA, "", nil); resp.StatusCode != want {
				t.Errorf("room %d: %d, want %d", i, resp.StatusCode, want)
			}
		}
		// Existing rooms keep working at capacity.
		if resp, _ := do(t, ts, "GET", "/r/capacity-room-00-abcdef/api/health", tokA, "", nil); resp.StatusCode != 200 {
			t.Errorf("existing room at capacity: %d", resp.StatusCode)
		}
	})
	t.Run("max subscribers", func(t *testing.T) {
		_, ts := newTest(t, func(l *limits) { l.MaxSubsPerRoom = 2 })
		x := connectSSE(t, ts, roomA, tokA, "device=x&device_id=dev-x")
		x.expect(t, "ready")
		connectSSE(t, ts, roomA, tokA, "device=y&device_id=dev-y").expect(t, "ready")
		req, _ := http.NewRequest("GET", ts.URL+"/r/"+roomA+"/api/events?device=z&device_id=dev-z", nil)
		req.Header.Set("Authorization", "Bearer "+tokA)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != 429 {
			t.Fatalf("3rd subscriber: %d, want 429", resp.StatusCode)
		}
		// A reconnecting device replaces its own stale connection instead of being locked out.
		x2 := connectSSE(t, ts, roomA, tokA, "device=x&device_id=dev-x")
		x2.expect(t, "ready")
		x.waitClosed(t)
	})
	t.Run("history item cap", func(t *testing.T) {
		_, ts := newTest(t, nil)
		for i := 0; i < 30; i++ {
			postJSON(t, ts, roomA, tokA, fmt.Sprintf(`{"text":"item-%02d","device":"a"}`, i))
		}
		_, hist := do(t, ts, "GET", "/r/"+roomA+"/api/history", tokA, "", nil)
		var items []map[string]any
		_ = json.Unmarshal([]byte(hist), &items)
		if len(items) != 24 || items[0]["text"] != "item-29" || items[23]["text"] != "item-06" {
			t.Fatalf("history cap: len=%d first=%v last=%v", len(items), items[0]["text"], items[len(items)-1]["text"])
		}
	})
	t.Run("room byte cap", func(t *testing.T) {
		s, ts := newTest(t, func(l *limits) { l.MaxRoomBytes = 4000 })
		for i := 0; i < 5; i++ {
			postJSON(t, ts, roomA, tokA, fmt.Sprintf(`{"text":"%d%s","device":"a"}`, i, strings.Repeat("x", 1000)))
		}
		_, hist := do(t, ts, "GET", "/r/"+roomA+"/api/history", tokA, "", nil)
		var items []map[string]any
		_ = json.Unmarshal([]byte(hist), &items)
		if len(items) != 2 {
			t.Fatalf("room byte cap kept %d items, want 2", len(items))
		}
		if _, _, hb := s.stats(); hb > 4000 {
			t.Fatalf("global accounting %d exceeds room cap", hb)
		}
	})
	t.Run("global byte cap evicts across rooms", func(t *testing.T) {
		s, ts := newTest(t, func(l *limits) { l.MaxGlobalBytes = 4000 })
		for i := 0; i < 2; i++ {
			postJSON(t, ts, roomA, tokA, fmt.Sprintf(`{"text":"%d%s","device":"a"}`, i, strings.Repeat("x", 1000)))
		}
		if code, _ := postJSON(t, ts, roomB, tokB, `{"text":"`+strings.Repeat("y", 1000)+`","device":"b"}`); code != 200 {
			t.Fatalf("post in B: %d", code)
		}
		_, ha := do(t, ts, "GET", "/r/"+roomA+"/api/history", tokA, "", nil)
		var items []map[string]any
		_ = json.Unmarshal([]byte(ha), &items)
		if len(items) != 1 {
			t.Fatalf("room A should have lost its oldest item, has %d", len(items))
		}
		if _, _, hb := s.stats(); hb > 4000 {
			t.Fatalf("global bytes %d exceed ceiling", hb)
		}
		// One item bigger than the whole ceiling is refused, not stored.
		if code, _ := postJSON(t, ts, roomB, tokB, `{"text":"`+strings.Repeat("z", 5000)+`","device":"b"}`); code != 503 {
			t.Fatalf("oversize vs ceiling: %d", code)
		}
	})
}

func TestSSEKeepalivePing(t *testing.T) {
	_, ts := newTest(t, nil)
	c := connectSSE(t, ts, roomA, tokA, "device=a&device_id=dev-a")
	c.expect(t, "ready")
	deadline := time.After(2 * time.Second)
	for {
		select {
		case ev := <-c.events:
			if ev.name == ":ping" {
				return
			}
		case <-deadline:
			t.Fatal("no keepalive ping")
		}
	}
}

func TestConcurrentTrafficRace(t *testing.T) {
	_, ts := newTest(t, nil)
	var clients []*sseClient
	for i := 0; i < 4; i++ {
		c := connectSSE(t, ts, roomA, tokA, fmt.Sprintf("device=d%d&device_id=dev-%d", i, i))
		c.expect(t, "ready")
		clients = append(clients, c)
	}
	var wg sync.WaitGroup
	for p := 0; p < 6; p++ {
		wg.Add(1)
		go func(p int) {
			defer wg.Done()
			for i := 0; i < 15; i++ {
				postJSON(t, ts, roomA, tokA, fmt.Sprintf(`{"text":"p%d-%d","device":"poster%d","device_id":"poster-%d"}`, p, i, p, p))
				do(t, ts, "GET", "/r/"+roomA+"/api/history", tokA, "", nil)
			}
		}(p)
	}
	wg.Add(1)
	go func() { // churn subscribers and kicks while traffic flows
		defer wg.Done()
		for i := 0; i < 10; i++ {
			c := connectSSE(t, ts, roomA, tokA, fmt.Sprintf("device=churn&device_id=churn-%d", i))
			c.expect(t, "ready")
			do(t, ts, "POST", "/r/"+roomA+"/api/devices/kick", tokA, fmt.Sprintf(`{"device_id":"churn-%d"}`, i), nil)
		}
	}()
	wg.Wait()
	// Every long-lived subscriber saw traffic and stayed healthy.
	for i, c := range clients {
		got := 0
		deadline := time.After(2 * time.Second)
	loop:
		for got < 20 {
			select {
			case ev, ok := <-c.events:
				if !ok {
					t.Fatalf("client %d closed", i)
				}
				if ev.name == "clip" {
					got++
				}
			case <-deadline:
				break loop
			}
		}
		if got < 20 {
			t.Errorf("client %d saw only %d clips", i, got)
		}
	}
}

func TestReadyIncludesStableInstanceID(t *testing.T) {
	s1, ts1 := newTest(t, nil)
	a := connectSSE(t, ts1, roomA, tokA, "device=a&device_id=dev-a")
	ra := a.expect(t, "ready")
	id1, _ := ra["instance_id"].(string)
	if id1 == "" || id1 != s1.instanceID {
		t.Fatalf("ready instance_id = %q, want server's %q", id1, s1.instanceID)
	}
	b := connectSSE(t, ts1, roomB, tokB, "device=b&device_id=dev-b")
	if id2, _ := b.expect(t, "ready")["instance_id"].(string); id2 != id1 {
		t.Fatalf("instance_id changed across connections: %q vs %q", id1, id2)
	}

	_, ts2 := newTest(t, nil)
	c := connectSSE(t, ts2, roomA, tokA, "device=a&device_id=dev-a")
	if id3, _ := c.expect(t, "ready")["instance_id"].(string); id3 == "" || id3 == id1 {
		t.Fatalf("a restarted server must report a different instance_id (got %q, first %q)", id3, id1)
	}
}
