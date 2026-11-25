package v3proto

import (
	"bytes"
	"crypto/ecdh"
	"encoding/binary"
	"fmt"
)

// Pairing platforms allowed in commit (§7.3).
var Platforms = map[string]bool{"macos": true, "windows": true, "android": true, "ios": true}

// PairCommit = SHA256("POLA3-COMMIT" || LP(EJ) || LP(nJ)).
func PairCommit(EJ, nJ []byte) []byte {
	return SHA256(bytes.Join([][]byte{[]byte("POLA3-COMMIT"), LP(EJ), LP(nJ)}, nil))
}

// Transcript is TH (§7.3).
func Transcript(sid, EH, nH, EJ, nJ []byte, name, platform, mode string) []byte {
	return SHA256(bytes.Join([][]byte{[]byte("POLA3-PAIR"), LP(sid), LP(EH), LP(nH), LP(EJ), LP(nJ),
		LP([]byte(name)), LP([]byte(platform)), LP([]byte(mode))}, nil))
}

// DH returns (Z, dh = SHA-256(Z)) for priv and a 65-byte SEC1 peer key.
// crypto/ecdh validates the point is on the curve.
func DH(priv *ecdh.PrivateKey, peer []byte) (z, dh []byte, err error) {
	if len(peer) != 65 || peer[0] != 4 {
		return nil, nil, ErrFormat
	}
	pub, err := ecdh.P256().NewPublicKey(peer)
	if err != nil {
		return nil, nil, err
	}
	z, err = priv.ECDH(pub)
	if err != nil {
		return nil, nil, err
	}
	return z, SHA256(z), nil
}

// PairKeys returns (k_seal, k_confirm) = HKDF(salt=TH, IKM=dh||S, "polaclip/v3/pair/keys", 64).
func PairKeys(th, dh, s []byte) ([]byte, []byte) {
	okm := HKDFExpand(HKDFExtract(th, append(append([]byte{}, dh...), s...)), []byte("polaclip/v3/pair/keys"), 64)
	return okm[:32], okm[32:]
}

// ProofJ = HMAC(k_confirm, "POLA3-J" || TH); ProofH likewise with "POLA3-H".
func ProofJ(kConfirm, th []byte) []byte { return HMAC(kConfirm, []byte("POLA3-J"), th) }

// ProofH is the host proof.
func ProofH(kConfirm, th []byte) []byte { return HMAC(kConfirm, []byte("POLA3-H"), th) }

// SAS = u64be(HKDF(salt=TH, IKM=dh, "polaclip/v3/pair/sas6", 8)) mod 10^6, 6 digits.
func SAS(th, dh []byte) string {
	v := binary.BigEndian.Uint64(HKDFExpand(HKDFExtract(th, dh), []byte("polaclip/v3/pair/sas6"), 8))
	return fmt.Sprintf("%06d", v%SASModulus)
}

// SlotToken = HMAC(invite_token, "POLA3-SLOT-TOKEN") (§7.1, N2).
func SlotToken(inviteToken []byte) []byte { return HMAC(inviteToken, []byte("POLA3-SLOT-TOKEN")) }

// SlotTokenHash = b64u(SHA-256(slot_token)) — what the relay stores.
func SlotTokenHash(slotToken []byte) string { return B64u(SHA256(slotToken)) }

// GrantAAD = "POLA3-GRANT" || TH (raw 32 bytes).
func GrantAAD(th []byte) []byte { return append([]byte("POLA3-GRANT"), th...) }

// SealGrant encrypts the grant JSON under k_seal.
func SealGrant(kSeal, th, nonce, grant []byte) ([]byte, error) {
	return GCMSeal(kSeal, nonce, grant, GrantAAD(th))
}

// OpenGrant decrypts a sealed grant.
func OpenGrant(kSeal, th, nonce, sealed []byte) ([]byte, error) {
	return GCMOpen(kSeal, nonce, sealed, GrantAAD(th))
}
