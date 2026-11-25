package v3proto

import "encoding/hex"

// GroupKeys are the per-epoch group keys (§3.2).
type GroupKeys struct {
	PRK      []byte
	Content  []byte // content_key_e: envelopes, lan_hint
	GroupMac []byte // group_mac_key_e: LAN direct auth, LAN hello, mDNS
}

// OwnerKeys are derived from owner_secret (§3.2). K7 registry_key is withdrawn (N1).
type OwnerKeys struct {
	PRK       []byte
	AuthRelay []byte // owner_auth_relay
	AuthLan   []byte // owner_auth_lan
}

// DeviceKeys are derived from device_secret_d (§3.2).
type DeviceKeys struct {
	PRK       []byte
	RelayAuth []byte // relay_auth_key_d
	LanAuth   []byte // lan_auth_key_d
	Wrap      []byte // wrap_key_d
}

func decodeID(id string) ([]byte, error) {
	if !IsHex32(id) {
		return nil, ErrFormat
	}
	return hex.DecodeString(id)
}

// DeriveGroupKeys derives content_key_e and group_mac_key_e.
func DeriveGroupKeys(roomID string, groupSecret []byte, epoch uint32) (GroupKeys, error) {
	room, err := decodeID(roomID)
	if err != nil || len(groupSecret) != 32 || epoch == 0 {
		return GroupKeys{}, ErrFormat
	}
	prk := HKDFExtract(room, groupSecret)
	return GroupKeys{
		PRK:      prk,
		Content:  HKDFExpand(prk, append([]byte("polaclip/v3/content"), u32be(epoch)...), 32),
		GroupMac: HKDFExpand(prk, append([]byte("polaclip/v3/group-mac"), u32be(epoch)...), 32),
	}, nil
}

// DeriveOwnerKeys derives owner_auth_relay / owner_auth_lan.
func DeriveOwnerKeys(roomID string, ownerSecret []byte) (OwnerKeys, error) {
	room, err := decodeID(roomID)
	if err != nil || len(ownerSecret) != 32 {
		return OwnerKeys{}, ErrFormat
	}
	prk := HKDFExtract(room, ownerSecret)
	return OwnerKeys{
		PRK:       prk,
		AuthRelay: HKDFExpand(prk, []byte("polaclip/v3/owner-auth/relay"), 32),
		AuthLan:   HKDFExpand(prk, []byte("polaclip/v3/owner-auth/lan"), 32),
	}, nil
}

// DeriveDeviceKeys derives relay_auth_key_d / lan_auth_key_d / wrap_key_d.
func DeriveDeviceKeys(roomID, deviceID string, deviceSecret []byte) (DeviceKeys, error) {
	room, err := decodeID(roomID)
	if err != nil {
		return DeviceKeys{}, err
	}
	dev, err := decodeID(deviceID)
	if err != nil || len(deviceSecret) != 32 {
		return DeviceKeys{}, ErrFormat
	}
	prk := HKDFExtract(append(append([]byte{}, room...), dev...), deviceSecret)
	return DeviceKeys{
		PRK:       prk,
		RelayAuth: HKDFExpand(prk, []byte("polaclip/v3/device/relay-auth"), 32),
		LanAuth:   HKDFExpand(prk, []byte("polaclip/v3/device/lan-auth"), 32),
		Wrap:      HKDFExpand(prk, []byte("polaclip/v3/device/wrap"), 32),
	}, nil
}

// DeviceSecretHash is b64u(SHA-256(device_secret)) (audit display only, K12).
func DeviceSecretHash(deviceSecret []byte) string { return B64u(SHA256(deviceSecret)) }
