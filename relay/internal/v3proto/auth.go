package v3proto

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Canonical-string labels (§5.1).
const (
	LabelReq   = "POLA3-REQ"
	LabelOwner = "POLA3-OWNER"
	LabelAdmin = "POLA3-ADMIN"
)

// Header names (§5).
const (
	HdrVer       = "X-Pola-Ver"
	HdrDevice    = "X-Pola-Device"
	HdrTs        = "X-Pola-Ts"
	HdrNonce     = "X-Pola-Nonce"
	HdrSig       = "X-Pola-Sig"
	HdrOwnerSig  = "X-Pola-Owner-Sig"
	HdrAdminSig  = "X-Pola-Admin-Sig"
	HdrSlotToken = "X-Pola-Slot-Token"
	HdrServerTs  = "X-Pola-Server-Ts"
	HdrLanHint   = "X-Pola-Lan-Hint"
	HdrAuth      = "X-Pola-Auth"
)

// Canonical builds canonical_req / canonical_owner / canonical_admin (§5.1).
func Canonical(label, method, path, rawQuery, deviceID string, ts int64, nonce string, body []byte) []byte {
	return joinLines(label, method, path, rawQuery, deviceID, strconv.FormatInt(ts, 10), nonce, Hex(SHA256(body)))
}

// Sign returns b64u(HMAC(key, canonical)).
func Sign(key, canonical []byte) string { return B64u(HMAC(key, canonical)) }

// SignedPath implements §5.1 (S6): the request path with the base URL's
// path prefix removed, in on-the-wire (escaped) form.
func SignedPath(base, full string) (string, error) {
	b, err := url.Parse(base)
	if err != nil {
		return "", err
	}
	f, err := url.Parse(full)
	if err != nil {
		return "", err
	}
	prefix := strings.TrimRight(b.EscapedPath(), "/")
	p := f.EscapedPath()
	if !strings.HasPrefix(p, prefix+"/") {
		return "", ErrFormat
	}
	return strings.TrimPrefix(p, prefix), nil
}

// AuthHeaders are the parsed §5 signature headers.
type AuthHeaders struct {
	Device   string // "" for admin-only requests
	Ts       int64
	Nonce    string // b64u form as sent (it is signed verbatim)
	Sig      []byte
	OwnerSig []byte // nil when absent
	AdminSig []byte // nil when absent
}

// ErrAuthHeaders means the headers were missing or malformed (→ 401).
var ErrAuthHeaders = errors.New("v3proto: bad auth headers")

// ParseAuthHeaders validates the §5.2 step-1 header set. requireDevice=false
// is used by the §10.5.3 admin routes (no X-Pola-Device, no X-Pola-Sig).
func ParseAuthHeaders(h http.Header, requireDevice bool) (AuthHeaders, error) {
	var a AuthHeaders
	if h.Get(HdrVer) != "3" {
		return a, ErrAuthHeaders
	}
	ts, err := ParseDecimal(h.Get(HdrTs))
	if err != nil || ts > 1<<40 {
		return a, ErrAuthHeaders
	}
	a.Ts = int64(ts)
	a.Nonce = h.Get(HdrNonce)
	if _, err := DecodeB64u(a.Nonce, 16); err != nil {
		return a, ErrAuthHeaders
	}
	sig := func(name string) ([]byte, bool, error) {
		v := h.Get(name)
		if v == "" {
			return nil, false, nil
		}
		b, err := DecodeB64u(v, 32)
		return b, true, err
	}
	var ok bool
	if requireDevice {
		a.Device = h.Get(HdrDevice)
		if !IsHex32(a.Device) {
			return a, ErrAuthHeaders
		}
		if a.Sig, ok, err = sig(HdrSig); err != nil || !ok {
			return a, ErrAuthHeaders
		}
	}
	if a.OwnerSig, _, err = sig(HdrOwnerSig); err != nil {
		return a, ErrAuthHeaders
	}
	if a.AdminSig, _, err = sig(HdrAdminSig); err != nil {
		return a, ErrAuthHeaders
	}
	return a, nil
}

// SkewOK implements the ±60 s check of §5.2 step 2.
func SkewOK(ts int64, now time.Time) bool {
	d := now.Unix() - ts
	return d <= SkewSeconds && d >= -SkewSeconds
}

// ClientCreds signs requests on behalf of a device (reference client helper).
type ClientCreds struct {
	DeviceID string
	DevKey   []byte // relay_auth_key / lan_auth_key / group_mac_key
	OwnerKey []byte // owner_auth_relay / owner_auth_lan (owner ops only)
	AdminKey []byte // admin token (room/init in token mode, admin close)
}

// SignRequest sets the §5 headers on req. path/rawQuery are the signed
// (base-stripped) path and the raw query; body is the exact body bytes.
func (c ClientCreds) SignRequest(req *http.Request, path string, body []byte, ts int64, nonce []byte) {
	n := B64u(nonce)
	req.Header.Set(HdrVer, "3")
	req.Header.Set(HdrTs, strconv.FormatInt(ts, 10))
	req.Header.Set(HdrNonce, n)
	rq := req.URL.RawQuery
	if c.DeviceID != "" {
		req.Header.Set(HdrDevice, c.DeviceID)
	}
	if c.DevKey != nil {
		req.Header.Set(HdrSig, Sign(c.DevKey, Canonical(LabelReq, req.Method, path, rq, c.DeviceID, ts, n, body)))
	}
	if c.OwnerKey != nil {
		req.Header.Set(HdrOwnerSig, Sign(c.OwnerKey, Canonical(LabelOwner, req.Method, path, rq, c.DeviceID, ts, n, body)))
	}
	if c.AdminKey != nil {
		req.Header.Set(HdrAdminSig, Sign(c.AdminKey, Canonical(LabelAdmin, req.Method, path, rq, c.DeviceID, ts, n, body)))
	}
}

// NonceCache is the §5.2 step-3 replay cache: entries live 120 s, at most
// 4096 per device. Reserve is atomic so two concurrent copies of one request
// cannot both pass; Release undoes a reservation whose request then failed.
type NonceCache struct {
	mu   sync.Mutex
	byID map[string]map[string]time.Time
}

// NewNonceCache returns an empty cache.
func NewNonceCache() *NonceCache { return &NonceCache{byID: map[string]map[string]time.Time{}} }

// Reserve returns (true, false) when nonce was unseen for scope; (false,
// false) on replay; (false, true) when the scope's cache is full.
func (c *NonceCache) Reserve(scope, nonce string, now time.Time) (ok, full bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	m := c.byID[scope]
	if m == nil {
		m = map[string]time.Time{}
		c.byID[scope] = m
	}
	if exp, seen := m[nonce]; seen && now.Before(exp) {
		return false, false
	}
	if len(m) >= NonceCapPerDev {
		for k, exp := range m {
			if !now.Before(exp) {
				delete(m, k)
			}
		}
		if len(m) >= NonceCapPerDev {
			return false, true
		}
	}
	m[nonce] = now.Add(NonceTTLSeconds * time.Second)
	return true, false
}

// Release forgets a reservation (the request failed verification, §5.2-7).
func (c *NonceCache) Release(scope, nonce string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if m := c.byID[scope]; m != nil {
		delete(m, nonce)
		if len(m) == 0 {
			delete(c.byID, scope)
		}
	}
}

// Purge drops expired entries.
func (c *NonceCache) Purge(now time.Time) {
	c.mu.Lock()
	defer c.mu.Unlock()
	for id, m := range c.byID {
		for k, exp := range m {
			if !now.Before(exp) {
				delete(m, k)
			}
		}
		if len(m) == 0 {
			delete(c.byID, id)
		}
	}
}

// Strict-JSON errors (S11).
var (
	ErrUnknownField = errors.New("unknown_field")
	ErrBadJSON      = errors.New("bad_request")
)

// DecodeStrict decodes exactly one JSON object into v, rejecting unknown
// fields (at every nesting level) with ErrUnknownField and anything else
// malformed with ErrBadJSON.
func DecodeStrict(data []byte, v any) error {
	t := bytes.TrimLeft(data, " \t\r\n")
	if len(t) == 0 || t[0] != '{' {
		return ErrBadJSON
	}
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	if err := dec.Decode(v); err != nil {
		if strings.HasPrefix(err.Error(), "json: unknown field ") {
			return ErrUnknownField
		}
		return ErrBadJSON
	}
	if _, err := dec.Token(); err != io.EOF {
		return ErrBadJSON
	}
	return nil
}
