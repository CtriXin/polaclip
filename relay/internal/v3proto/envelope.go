package v3proto

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"strconv"
)

// Envelope is the §4.1 outer clip envelope. Field order matches the spec so
// json.Marshal reproduces §14 E8 byte for byte.
type Envelope struct {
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
	Nonce          string `json:"nonce"`
	Ciphertext     string `json:"ciphertext"`
}

// EnvelopeFields lists the only allowed top-level envelope keys (§4.1, S11).
var EnvelopeFields = []string{"v", "kind", "alg", "room_id", "key_epoch", "sender_device_id", "instance_id",
	"seq", "ts", "meta_kind", "ephemeral", "ttl_seconds", "target_device_id", "nonce", "ciphertext"}

// Marshal renders the envelope in canonical field order without HTML escaping.
func (e *Envelope) Marshal() []byte {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(e)
	return bytes.TrimRight(buf.Bytes(), "\n")
}

// AAD builds the 11-line §4.2 AAD.
func (e *Envelope) AAD() []byte {
	eph := "0"
	if e.Ephemeral {
		eph = "1"
	}
	return joinLines("POLA3-AAD", e.RoomID, itoa(uint64(e.KeyEpoch)), e.SenderDeviceID, e.InstanceID,
		itoa(e.Seq), strconv.FormatInt(e.Ts, 10), e.MetaKind, eph, strconv.Itoa(e.TTLSeconds), e.TargetDeviceID)
}

// Validate enforces the §4.1 charset and range rules (the context checks —
// room / sender / epoch — are the caller's).
func (e *Envelope) Validate() error {
	bad := func(f string) error { return fmt.Errorf("%w: %s", ErrFormat, f) }
	switch {
	case e.V != Version:
		return bad("v")
	case e.Kind != "e2ee":
		return bad("kind")
	case e.Alg != "A256GCM":
		return bad("alg")
	case !IsHex32(e.RoomID):
		return bad("room_id")
	case e.KeyEpoch < 1:
		return bad("key_epoch")
	case !IsHex32(e.SenderDeviceID):
		return bad("sender_device_id")
	case e.Seq < 1 || e.Seq > MaxSeq:
		return bad("seq")
	case e.Ts < 0:
		return bad("ts")
	case e.MetaKind != "text" && e.MetaKind != "image":
		return bad("meta_kind")
	case e.TargetDeviceID != "" && !IsHex32(e.TargetDeviceID):
		return bad("target_device_id")
	}
	if e.Ephemeral {
		if e.TTLSeconds < 1 || e.TTLSeconds > MaxTTLSeconds {
			return bad("ttl_seconds")
		}
	} else if e.TTLSeconds != 0 {
		return bad("ttl_seconds")
	}
	if _, err := DecodeB64u(e.InstanceID, 8); err != nil {
		return bad("instance_id")
	}
	if _, err := DecodeB64u(e.Nonce, 12); err != nil {
		return bad("nonce")
	}
	if len(e.Ciphertext) < 22 || !b64uRe.MatchString(e.Ciphertext) {
		return bad("ciphertext")
	}
	if _, err := DecodeB64u(e.Ciphertext, -1); err != nil {
		return bad("ciphertext")
	}
	return nil
}

// Seal encrypts inner under contentKey with nonce (12 B) and fills Nonce/Ciphertext.
func (e *Envelope) Seal(contentKey, nonce, inner []byte) error {
	e.Nonce = B64u(nonce)
	ct, err := GCMSeal(contentKey, nonce, inner, e.AAD())
	if err != nil {
		return err
	}
	e.Ciphertext = B64u(ct)
	return nil
}

// Open validates the outer envelope and authenticates/decrypts the inner bytes.
func (e *Envelope) Open(contentKey []byte) ([]byte, error) {
	if err := e.Validate(); err != nil {
		return nil, err
	}
	nonce, _ := DecodeB64u(e.Nonce, 12)
	ct, _ := DecodeB64u(e.Ciphertext, -1)
	return GCMOpen(contentKey, nonce, ct, e.AAD())
}

// InnerHeader is the §4.3 header JSON (field order matches §14 E4/E14).
type InnerHeader struct {
	V      int    `json:"v"`
	Kind   string `json:"kind"`
	Mime   string `json:"mime,omitempty"`
	Len    int    `json:"len"`
	SHA256 string `json:"sha256"`
}

// ImageMimes is the §4.3 allow-list.
var ImageMimes = map[string]bool{"image/png": true, "image/jpeg": true, "image/gif": true,
	"image/webp": true, "image/heic": true, "image/tiff": true}

// BuildInner frames u32be(len(header)) || header || raw || zero pad.
// padTo > 0 pads the inner to exactly padTo bytes (must be >= unpadded length).
func BuildInner(kind, mime string, raw []byte, padTo int) ([]byte, []byte, error) {
	if len(raw) > MaxRawBytes {
		return nil, nil, ErrFormat
	}
	h := InnerHeader{V: Version, Kind: kind, Mime: mime, Len: len(raw), SHA256: B64u(SHA256(raw))}
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(h)
	header := bytes.TrimRight(buf.Bytes(), "\n")
	if len(header) > MaxHeader {
		return nil, nil, ErrFormat
	}
	out := append(u32be(uint32(len(header))), header...)
	out = append(out, raw...)
	if padTo > 0 {
		if padTo < len(out) {
			return nil, nil, ErrFormat
		}
		out = append(out, make([]byte, padTo-len(out))...)
	}
	return out, header, nil
}

// ErrInner is returned by ParseInner for any §4.3 / §4.6-7 violation.
var ErrInner = errors.New("v3proto: inner rejected")

// ParseInner applies the receiver rules of §4.3 / §4.6-7 including the
// inner/outer consistency table.
func ParseInner(inner []byte, metaKind string, ephemeral bool) (InnerHeader, []byte, error) {
	var h InnerHeader
	if len(inner) < 4 {
		return h, nil, ErrInner
	}
	hl := binary.BigEndian.Uint32(inner[:4])
	if hl < 2 || hl > MaxHeader || uint64(4)+uint64(hl) > uint64(len(inner)) {
		return h, nil, ErrInner
	}
	if err := json.Unmarshal(inner[4:4+hl], &h); err != nil {
		return h, nil, ErrInner
	}
	rest := inner[4+hl:]
	if h.V != Version || h.Len < 0 || h.Len > len(rest) || h.Len > MaxRawBytes || h.Len > math.MaxInt32 {
		return h, nil, ErrInner
	}
	for _, b := range rest[h.Len:] {
		if b != 0 {
			return h, nil, ErrInner
		}
	}
	raw := rest[:h.Len]
	if h.SHA256 != B64u(SHA256(raw)) {
		return h, nil, ErrInner
	}
	switch h.Kind {
	case "text":
		if metaKind != "text" || h.Mime != "" {
			return h, nil, ErrInner
		}
	case "otp":
		if metaKind != "text" || !ephemeral || h.Mime != "" {
			return h, nil, ErrInner
		}
	case "image":
		if metaKind != "image" || !ImageMimes[h.Mime] {
			return h, nil, ErrInner
		}
	default:
		return h, nil, ErrInner
	}
	return h, raw, nil
}
