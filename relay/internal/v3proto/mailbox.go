package v3proto

import (
	"encoding/json"
	"fmt"
	"strconv"
)

// MaxMailboxCiphertext is the maximum decoded mailbox ciphertext size.
const MaxMailboxCiphertext = 16 << 10

// MailboxMsg is the §6.5 per-device owner→device control message.
type MailboxMsg struct {
	V          int    `json:"v"`
	Kind       string `json:"kind"` // "rekey" | "roster"
	RoomID     string `json:"room_id"`
	DeviceID   string `json:"device_id"` // recipient
	KeyEpoch   uint32 `json:"key_epoch"`
	RosterRev  uint64 `json:"roster_rev"`
	Nonce      string `json:"nonce"`
	Ciphertext string `json:"ciphertext"`
}

// MailboxAAD builds the 6-line §6.5 AAD.
func MailboxAAD(kind, roomID, deviceID string, epoch uint32, rev uint64) []byte {
	return joinLines("POLA3-MBOX", kind, roomID, deviceID, itoa(uint64(epoch)), itoa(rev))
}

// LeaveProof authenticates a member's E2EE leave control envelope.
func LeaveProof(wrapKey []byte, roomID, deviceID string, epoch uint32) string {
	return B64u(HMAC(wrapKey, joinLines("POLA3-LEAVE", roomID, deviceID, strconv.FormatUint(uint64(epoch), 10))))
}

// AAD returns the message's AAD.
func (m *MailboxMsg) AAD() []byte {
	return MailboxAAD(m.Kind, m.RoomID, m.DeviceID, m.KeyEpoch, m.RosterRev)
}

// Validate checks charset / range (relay-side schema check).
func (m *MailboxMsg) Validate() error {
	bad := func(f string) error { return fmt.Errorf("%w: %s", ErrFormat, f) }
	switch {
	case m.V != Version:
		return bad("v")
	case m.Kind != "rekey" && m.Kind != "roster":
		return bad("kind")
	case !IsHex32(m.RoomID):
		return bad("room_id")
	case !IsHex32(m.DeviceID):
		return bad("device_id")
	case m.KeyEpoch < 1:
		return bad("key_epoch")
	case m.RosterRev < 1 || m.RosterRev > MaxSeq:
		return bad("roster_rev")
	}
	if _, err := DecodeB64u(m.Nonce, 12); err != nil {
		return bad("nonce")
	}
	if ct, err := DecodeB64u(m.Ciphertext, -1); err != nil || len(ct) < 16 || len(ct) > MaxMailboxCiphertext {
		return bad("ciphertext")
	}
	return nil
}

// Seal encrypts plaintext under wrapKey.
func (m *MailboxMsg) Seal(wrapKey, nonce, plaintext []byte) error {
	ct, err := GCMSeal(wrapKey, nonce, plaintext, m.AAD())
	if err != nil {
		return err
	}
	m.Nonce, m.Ciphertext = B64u(nonce), B64u(ct)
	return nil
}

// Open decrypts the message.
func (m *MailboxMsg) Open(wrapKey []byte) ([]byte, error) {
	if err := m.Validate(); err != nil {
		return nil, err
	}
	n, _ := DecodeB64u(m.Nonce, 12)
	ct, _ := DecodeB64u(m.Ciphertext, -1)
	return GCMOpen(wrapKey, n, ct, m.AAD())
}

// RosterEntry is one member-visible roster row (no secrets).
type RosterEntry struct {
	DeviceID string `json:"device_id"`
	Name     string `json:"name"`
	Platform string `json:"platform"`
	Role     string `json:"role"`
}

// MailboxPlain is the decrypted rekey / roster body.
type MailboxPlain struct {
	V           int           `json:"v"`
	Kind        string        `json:"kind"`
	KeyEpoch    uint32        `json:"key_epoch"`
	RosterRev   uint64        `json:"roster_rev"`
	GroupSecret string        `json:"group_secret,omitempty"`
	Roster      []RosterEntry `json:"roster"`
	IssuedBy    string        `json:"issued_by"`
	Ts          int64         `json:"ts"`
}

// CheckMailboxPlain applies the §6.5 receiver rules: outer/inner agreement,
// issued_by == owner, exactly one owner == ownerID, everyone else member,
// self present, no owner_secret / registry fields.
func CheckMailboxPlain(m *MailboxMsg, plain []byte, ownerID, self string) (MailboxPlain, error) {
	var p MailboxPlain
	var raw map[string]json.RawMessage
	if json.Unmarshal(plain, &raw) != nil || json.Unmarshal(plain, &p) != nil {
		return p, ErrFormat
	}
	if _, ok := raw["owner_secret"]; ok {
		return p, ErrFormat
	}
	if _, ok := raw["registry"]; ok {
		return p, ErrFormat
	}
	if p.V != Version || p.Kind != m.Kind || p.KeyEpoch != m.KeyEpoch || p.RosterRev != m.RosterRev || p.IssuedBy != ownerID {
		return p, ErrFormat
	}
	if m.Kind == "rekey" {
		if _, err := DecodeB64u(p.GroupSecret, 32); err != nil {
			return p, ErrFormat
		}
	} else if p.GroupSecret != "" {
		return p, ErrFormat
	}
	owners, me := 0, false
	for _, r := range p.Roster {
		switch r.Role {
		case "owner":
			owners++
			if r.DeviceID != ownerID {
				return p, ErrFormat
			}
		case "member":
		default:
			return p, ErrFormat
		}
		if r.DeviceID == self {
			me = true
		}
	}
	if owners != 1 || !me {
		return p, ErrFormat
	}
	return p, nil
}

// LanHintAAD is "POLA3-LANHINT\n" room "\n" epoch "\n" device (§9.2).
func LanHintAAD(roomID string, epoch uint32, deviceID string) []byte {
	return joinLines("POLA3-LANHINT", roomID, strconv.FormatUint(uint64(epoch), 10), deviceID)
}

// SealLanHint returns b64u(nonce) "." b64u(ct).
func SealLanHint(contentKey []byte, roomID string, epoch uint32, deviceID, lanURL string, nonce []byte) (string, error) {
	ct, err := GCMSeal(contentKey, nonce, []byte(lanURL), LanHintAAD(roomID, epoch, deviceID))
	if err != nil {
		return "", err
	}
	return B64u(nonce) + "." + B64u(ct), nil
}

// OpenLanHint reverses SealLanHint. Callers MUST still apply the §9.2
// address rules to the result.
func OpenLanHint(contentKey []byte, roomID string, epoch uint32, deviceID, hint string) (string, error) {
	if len(hint) > MaxLanHint {
		return "", ErrFormat
	}
	for i := 0; i < len(hint); i++ {
		if hint[i] == '.' {
			n, err1 := DecodeB64u(hint[:i], 12)
			ct, err2 := DecodeB64u(hint[i+1:], -1)
			if err1 != nil || err2 != nil {
				return "", ErrFormat
			}
			pt, err := GCMOpen(contentKey, n, ct, LanHintAAD(roomID, epoch, deviceID))
			return string(pt), err
		}
	}
	return "", ErrFormat
}

// ValidLanHintSyntax is the relay-side check: ≤256 chars, b64u "." b64u.
func ValidLanHintSyntax(hint string) bool {
	if hint == "" || len(hint) > MaxLanHint {
		return false
	}
	dot := -1
	for i := 0; i < len(hint); i++ {
		c := hint[i]
		switch {
		case c == '.':
			if dot >= 0 {
				return false
			}
			dot = i
		case c >= 'A' && c <= 'Z', c >= 'a' && c <= 'z', c >= '0' && c <= '9', c == '-', c == '_':
		default:
			return false
		}
	}
	return dot == 16 && len(hint) > 17+21
}

// LanHelloProof is b64u(HMAC(group_mac, "POLA3-LAN-HELLO\n" room "\n" device "\n" n_b64u)).
func LanHelloProof(groupMac []byte, roomID, deviceID, nB64u string) string {
	return B64u(HMAC(groupMac, joinLines("POLA3-LAN-HELLO", roomID, deviceID, nB64u)))
}

// MDNSTag is b64u(HMAC(group_mac, "POLA3-MDNS\n" room "\n" day)[0:8]).
func MDNSTag(groupMac []byte, roomID string, unix int64) string {
	return B64u(HMAC(groupMac, joinLines("POLA3-MDNS", roomID, strconv.FormatInt(unix/86400, 10)))[:8])
}
