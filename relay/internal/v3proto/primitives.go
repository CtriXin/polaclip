// Package v3proto implements the PolaClip Sync Protocol v3 wire primitives
// (PROTOCOL_V3.md v3.0-rc3) with the Go standard library only.
//
// It is the reference used by polaclip-relay (request authentication, strict
// schemas) and by the relay test-suite / interop clients (envelope, mailbox,
// lan_hint and pairing helpers). Every function is written from the spec
// text; spec/v3/vectors.json is the conformance oracle (see vectors_test.go).
package v3proto

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"regexp"
	"strconv"
	"strings"
)

// Protocol constants (§4.7, §7.1, §10.5).
const (
	Version          = 3
	MaxBody          = 16 << 20           // 16,777,216: relay / hub body limit
	MaxHeader        = 4096               // inner header JSON
	MaxRawBytes      = 12<<20 - 8<<10     // 12,574,720
	EnvelopeOverhead = 4 + MaxHeader + 16 // 4116: u32 prefix + MAX_HEADER + GCM tag
	MaxSeq           = 1<<53 - 1          // §4.1
	MaxTTLSeconds    = 3600               // §4.1
	MaxLanHint       = 256                // §9.2
	SkewSeconds      = 60                 // §5.2
	NonceTTLSeconds  = 120                // §5.2
	NonceCapPerDev   = 4096               // §5.2
	PairWindowSecs   = 120                // §7.1
	CommitQuota      = 3                  // §7.1, per mode per window
	SASAttempts      = 3                  // §7.1 N3
	SASModulus       = 1000000            // §7.3
	MaxPairName      = 64                 // §7.3
)

// ErrFormat is returned for any charset / length / range violation.
var ErrFormat = errors.New("v3proto: bad format")

var (
	hex32Re = regexp.MustCompile(`^[0-9a-f]{32}$`)
	b64uRe  = regexp.MustCompile(`^[A-Za-z0-9_-]*$`)
	decRe   = regexp.MustCompile(`^(0|[1-9][0-9]*)$`)
)

// IsHex32 reports whether s is a 32-char lowercase hex id (room_id / device_id).
func IsHex32(s string) bool { return hex32Re.MatchString(s) }

// B64u encodes without padding (§2).
func B64u(b []byte) string { return base64.RawURLEncoding.EncodeToString(b) }

// DecodeB64u strictly decodes unpadded base64url. It rejects '=', '+', '/',
// whitespace and non-canonical trailing bits. n >= 0 additionally requires the
// decoded length to be exactly n.
func DecodeB64u(s string, n int) ([]byte, error) {
	if !b64uRe.MatchString(s) {
		return nil, ErrFormat
	}
	b, err := base64.RawURLEncoding.Strict().DecodeString(s)
	if err != nil {
		return nil, ErrFormat
	}
	if n >= 0 && len(b) != n {
		return nil, ErrFormat
	}
	return b, nil
}

// B64uDecodedLen returns the decoded length of a syntactically valid
// unpadded b64u string without decoding it.
func B64uDecodedLen(s string) int { return base64.RawURLEncoding.DecodedLen(len(s)) }

// ParseDecimal parses a canonical non-negative decimal (no sign, no leading zeros).
func ParseDecimal(s string) (uint64, error) {
	if !decRe.MatchString(s) || len(s) > 20 {
		return 0, ErrFormat
	}
	return strconv.ParseUint(s, 10, 64)
}

// Hex is lowercase hex.
func Hex(b []byte) string { return hex.EncodeToString(b) }

// SHA256 returns SHA-256(b).
func SHA256(b []byte) []byte { s := sha256.Sum256(b); return s[:] }

// HMAC returns HMAC-SHA256(key, parts...).
func HMAC(key []byte, parts ...[]byte) []byte {
	m := hmac.New(sha256.New, key)
	for _, p := range parts {
		m.Write(p)
	}
	return m.Sum(nil)
}

// Equal is a constant-time comparison.
func Equal(a, b []byte) bool { return hmac.Equal(a, b) }

// HKDFExtract is RFC 5869 Extract with SHA-256.
func HKDFExtract(salt, ikm []byte) []byte { return HMAC(salt, ikm) }

// HKDFExpand is RFC 5869 Expand with SHA-256.
func HKDFExpand(prk, info []byte, l int) []byte {
	var out, t []byte
	for c := byte(1); len(out) < l; c++ {
		t = HMAC(prk, t, info, []byte{c})
		out = append(out, t...)
	}
	return out[:l]
}

func u32be(x uint32) []byte { b := make([]byte, 4); binary.BigEndian.PutUint32(b, x); return b }

// LP is u16be(len(x)) || x (§2).
func LP(x []byte) []byte {
	b := make([]byte, 2, 2+len(x))
	binary.BigEndian.PutUint16(b, uint16(len(x)))
	return append(b, x...)
}

// GCMSeal is AES-256-GCM; output = C || tag16.
func GCMSeal(key, nonce, pt, aad []byte) ([]byte, error) {
	g, err := newGCM(key, nonce)
	if err != nil {
		return nil, err
	}
	return g.Seal(nil, nonce, pt, aad), nil
}

// GCMOpen authenticates and decrypts.
func GCMOpen(key, nonce, ct, aad []byte) ([]byte, error) {
	g, err := newGCM(key, nonce)
	if err != nil {
		return nil, err
	}
	return g.Open(nil, nonce, ct, aad)
}

func newGCM(key, nonce []byte) (cipher.AEAD, error) {
	if len(key) != 32 || len(nonce) != 12 {
		return nil, ErrFormat
	}
	blk, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(blk)
}

func joinLines(parts ...string) []byte { return []byte(strings.Join(parts, "\n")) }

func itoa(x uint64) string { return strconv.FormatUint(x, 10) }
