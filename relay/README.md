# polaclip-relay

Blind relay for **PolaClip Sync Protocol v3** (`PROTOCOL_V3.md`, v3.0-rc3).
One zero-dependency Go binary (Go 1.22+, standard library only).

The relay only ever sees end-to-end-encrypted envelopes (AES-256-GCM, §4). It
authenticates every request with per-device HMAC signatures (§5), keeps a
small persisted registry (single owner, devices, permanent revocation list,
per-device mailboxes), relays invite pairing (§7) and enforces the `private` /
`public` operating profiles (§10.5). There is **no** v1/v2 compatibility: no
bearer tokens, no `?token=`, no plaintext clips, no auto-provisioned rooms.

```
go test -race ./...                                   # unit + end-to-end tests
go run ./cmd/v3vec -q -check ../PROTOCOL_V3.md -verify-json ../spec/v3/vectors.json
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o polaclip-relay ./cmd/polaclip-relay
```

## Self-host in one command

```
# private (default): only holders of the admin token can create rooms
openssl rand 32 | base64 | tr '+/' '-_' | tr -d '=\n' > admin.token && chmod 600 admin.token
polaclip-relay -profile private -admin-token-file ./admin.token -state-file ./state.json
```

```
# public: anyone can create rooms, with the public limits below
polaclip-relay -profile public -state-file ./state.json
```

The relay listens on `127.0.0.1:8768` by default; put a TLS reverse proxy in
front (SSE needs response buffering off, e.g. Caddy `flush_interval -1`).
Clients are configured with the relay base URL, e.g. `https://relay.example.com`
or `https://relay.example.com/polaclip` behind a path prefix (start the relay
with `-base-path /polaclip`, or let the proxy strip the prefix). Signatures are
computed over the path *relative to the base URL*, so both deployments verify
identically (§5.1, vectors R8–R9).

| Flag | Default | Meaning |
|---|---|---|
| `-listen` | `127.0.0.1:8768` | main listener |
| `-admin-listen` | — | optional extra **loopback-only** listener serving only `/admin/` |
| `-base-path` | `""` | path prefix the relay is mounted under |
| `-state-file` | `./polaclip-relay-state.json` | registry state, written `0600` via temp file + fsync + rename |
| `-profile` | `private` | `private` \| `public` (`--profile` also works) |
| `-rooms` | `token` (private) / `open` (public) | `token`: `room/init` needs `X-Pola-Admin-Sig`; `open`: anyone, rate-limited |
| `-admin-token-file` | — | b64u 32-byte admin token, file mode **must** be `0600`. Required for `-rooms=token`; enables admin close |
| `-trusted-proxy` | — | CIDRs whose `X-Forwarded-For` is trusted for per-IP quotas |
| `-max-text-bytes` `-max-image-bytes` `-max-devices-per-room` (`-max-devices`) `-max-clips-per-min` `-max-bytes-per-day` `-history-ttl-seconds` (`-history-ttl`) `-rooms-per-ip-hour` | profile | per-limit overrides; explicit flag wins over the profile |

Starting with no flags means `private` + `-rooms=token`, which refuses to start
without `-admin-token-file`.

## Profiles and limits (§10.5)

| Limit | `public` | `private` |
|---|---|---|
| `max_text_bytes` (text / OTP raw bytes) | 262,144 (256 KiB) | 12,574,720 (`MAX_RAW_BYTES`) |
| `max_image_bytes` | 5,242,880 (5 MiB) | 12,574,720 |
| `max_devices_per_room` | 6 | 24 |
| `max_clips_per_min` (per room) | 60 | 0 = unlimited |
| `max_bytes_per_day` (per room, ciphertext) | 209,715,200 (200 MiB) | 0 = unlimited |
| `history_ttl_seconds` | 600 | 0 = no time expiry |
| `rooms_per_ip_hour` (not published) | 5 | 5 |

The relay checks size on the decoded ciphertext: `len ≤ max_{meta_kind}_bytes + 4116`
(`ENVELOPE_OVERHEAD`). Every limit answers `429` with exactly
`{"error":"quota","limit":"<field>"}`; the three time-window limits add
`Retry-After`. Rejected requests never count. Counters are in memory only.

## API

All room routes are `/r/{room_id}/api/…` (`room_id` = 32 lowercase hex).
Auth columns: `dev` = device signature (`X-Pola-Ver`, `X-Pola-Device`,
`X-Pola-Ts` ±60 s, `X-Pola-Nonce` 120 s replay cache, `X-Pola-Sig`); `owner` =
`dev` + `X-Pola-Owner-Sig` from the room's single owner; `slot` =
`X-Pola-Slot-Token`; `admin` = `X-Pola-Admin-Sig` from loopback. Unknown,
revoked and stale requests are rejected before any body byte is read. Every
JSON body is strict: unknown fields → `400 {"error":"unknown_field"}`.

| Route | Auth | Notes |
|---|---|---|
| `GET /api/health` | — | `{"ok","service","protocol":3,"ts","server_ts","rooms","profile","limits"{6},"features"}` |
| `POST room/init` | dev (+admin in token mode) | `{"owner_auth","device":{"device_id","relay_auth_key"},"epoch":1}`; signed with the body's `relay_auth_key`; `409 exists`; `429 rooms_per_ip_hour` |
| `GET devices` | dev | `[{"device_id","role","online","connected_at","lan_hint"}]` (`role` is a UI hint only) |
| `POST devices/enroll` | owner | `{"device_id","relay_auth_key","created_at"}` → member; `429 max_devices_per_room`; revoked ids can never return |
| `POST devices/kick` | owner | `{"device_id","next_epoch","mailbox":[rekey…]}`: atomic revoke + epoch+1 + rekey for every surviving device; owner → `409 owner_cannot_be_kicked`; incomplete rekey → `409 conflict` |
| `POST devices/leave` | dev | member self-revoke; owner → `409 owner_cannot_leave` |
| `POST epoch` | owner | `{"next_epoch","mailbox":[rekey…]}` (after a leave or manual reset) |
| `GET mailbox` | dev | `{"messages":[rekey?, roster?],"epoch","roster_rev"}`; behind with nothing to apply → `410 mailbox_expired` |
| `POST mailbox` | owner | `{"messages":[roster…]}` covering every member, `roster_rev` strictly increasing |
| `POST mailbox/ack` | dev | relay extension: `{"key_epoch","roster_rev"}` drops applied messages early |
| `POST clip` | dev | §4.5: `application/json` only (`415`), `kind != "e2ee"` → `422 e2ee_required`, `meta_kind ∈ {text,image}`, `sender_device_id == X-Pola-Device` (`403`), `key_epoch == epoch` (`409 stale_epoch`), quotas → `429`; returns `{"id":"<boot>:<n>","delivered":k}` |
| `GET clip` | dev | newest shared envelope (`204` if none) |
| `GET history` | dev | `{"items":[…newest first, no ciphertext],"epoch"}` |
| `GET history/{id}/raw` | dev | full envelope, always `application/json` |
| `GET events` | dev | SSE; optional `meta=1`, `since=<boot>:<n>`, header `X-Pola-Lan-Hint` |
| `POST pair/slots` | owner | `{"sid","slot_token_hash","expires_in"≤120}` opens the invite window |
| `DELETE pair/slots/{sid}` | owner | closes it |
| `POST pair/{sid}/commit`, `POST pair/{sid}/reveal`, `GET pair/{sid}/wait?session_id=` | slot | forwarded to the owner as `event: pair`; missing / wrong token or closed window → `404` (no quota used); ≤ 3 commits per window (`429 pair_quota`), ≤ 12 commit+reveal requests; owner offline → `503`; no answer in 25 s → `504` |
| `POST pair/{sid}/respond` | owner | `{"req_id","status","body"}` answers one forwarded request |
| `DELETE /admin/rooms/{room_id}` (alias `POST …/close`) | admin, loopback only | closes and purges the room; any `Forwarded`/`X-Forwarded-*`/`X-Real-IP` header or non-loopback peer → `404` |

Withdrawn routes (`devices/role`, `owner/rotate`, `registry`, v2 `pair/exchange`,
`GET /`) return `404`.

SSE events: `ready {"devices","latest_id","epoch","roster_rev","server_ts","instance_id"}`,
`clip` (envelope + `id`, `created_at`), `devices {"devices":[…],"left"?}`,
`mailbox {"key_epoch","roster_rev"}`, `revoked {"reason":"kicked"|"left","device_id"}`
or `{"reason":"closed"}`, `pair {"sid","step","req_id","body"}` (owner only), `: ping` every 20 s.

## Storage

* **Memory only:** clips, history, ciphertext, ephemeral and targeted
  envelopes, lan hints, quota counters, the nonce cache. A restart empties
  history. `ephemeral` and targeted clips are relayed live and never stored.
* **On disk (`0600`):** per room the owner id, `owner_auth_relay`, epoch,
  roster revision, device ids + `relay_auth_key`, the permanent revocation
  list and pending mailbox messages (already encrypted to each device). None
  of these can decrypt any content.
* Rooms where no second device was ever enrolled are deleted after 24 h;
  other rooms after 90 days without activity; mailbox messages after 30 days.

## Public relay

A public PolaClip relay runs this same binary with `-profile public`:

1. **Ciphertext only.** It forwards §4 E2EE envelopes and cannot read clip
   content, device names or LAN addresses. It does see metadata: who is
   online, when and how much is sent, `meta_kind` (text / image), `ephemeral`
   and targeting.
2. **No clip persistence.** Clips stay in memory for at most
   `history_ttl_seconds` (10 minutes) and vanish on restart; only the device
   registry, revocation list and encrypted mailboxes are written to disk.
3. **No accounts.** No sign-up, e-mail or phone number. Groups come from
   pairing; a room with no second device after 24 h is reclaimed.
4. **Exact limits:** text 256 KiB, image 5 MiB, 6 devices per group, 60 clips
   per minute, 200 MiB per group per day, 10-minute history, 5 new groups per
   IP per hour. Same-Wi-Fi LAN sync is not subject to these limits (up to
   12 MiB per item).
5. **Self-host instead:** `polaclip-relay -profile private -admin-token-file ./admin.token -state-file ./state.json`.
6. Best effort: a public relay may rate-limit or close rooms (admin close);
   clients fall back to LAN sync. For anything important, self-host.

## Test vectors

`../spec/v3/vectors.json` is generated by `cmd/v3vec` (`-export-json`) from
the spec text and is the shared conformance file for every client:
`internal/v3proto` asserts all 87 §14 vectors plus the tamper / negative cases,
and the relay tests replay R10–R13 and E8/R3 over HTTP (with and without
`-base-path`).

### PinSync v1 (PROTOCOL_V3.md §18)

PinSync (pinboard sync) needs **no relay code**: its messages are ordinary v3
envelopes (`meta_kind:"text"`, `ephemeral:true`, `ttl_seconds:60`, inner
`kind:"pin"`), so the relay forwards them live and never stores them.

- `cmd/polaclip-relay/pinsync_test.go` locks that in: a PinSync-shaped clip
  reaches online peers over SSE and never shows up in `/api/history`,
  `GET /api/clip`, `/api/history/{id}/raw` or catch-up, in both profiles.
- `internal/pinsync` is the Go reference implementation of the client-side
  rules (digest, LWW merge, normalization, bulk-delete gate, `.pcvault`). It is
  not linked into the relay binary; it generates and verifies
  `../spec/pin-sync-vectors.json`, the conformance file for the four clients:

```sh
go test ./internal/pinsync                              # verify the committed vectors
go test ./internal/pinsync -run 'TestVectors$' -update  # regenerate after a spec change
```
