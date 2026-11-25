# polaclip-relay

Public, multi-room, end-to-end-encrypted **blind relay** for PolaClip. One small
zero-dependency Go binary (Go 1.22+). It speaks PolaClip sync protocol **v2.1** —
the same wire format as the embedded macOS `LocalSyncHub` — once per room under
`/r/{room_id}/api/…`. It routes opaque `kind: "e2ee"` envelopes and never
inspects, decrypts, logs or persists clip content: everything lives in RAM only.

```
go test -race ./...                       # unit tests
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" \
  -o /tmp/polaclip-relay-arm64 ./cmd/polaclip-relay
polaclip-relay --listen 127.0.0.1:8768    # default; put a TLS reverse proxy in front
```

## API

`GET /api/health` (no auth) →
`{"ok":true,"service":"polaclip-relay","protocol":"v2.1","features":["rooms","e2ee","lan_signal","target_device_id","ephemeral","kick"]}`

Per room (`room_id` = 16–64 chars of `[A-Za-z0-9_-]`, else `400`). Auth is
`Authorization: Bearer <room_auth>`, `X-Token`, or `?token=`.

| Route | Notes |
|---|---|
| `GET  /r/{room}/api/health` | `{"ok":true}` (authenticated; doubles as a token check) |
| `GET  /r/{room}/api/devices` | online devices, de-duplicated by `device_id`, with optional `lan_url` |
| `POST /r/{room}/api/devices/kick` | `{"device_id"}` or `{"device"}` → `{"kicked":n}`; target gets `event: revoked` and its stream is closed |
| `POST /r/{room}/api/clip` | `kind`: `text`, `image`, `otp`, `e2ee` (also bare `text/plain` or `image/*` bodies + `X-Device*` headers) |
| `GET  /r/{room}/api/clip[?raw=1]` | latest shared clip (`204` if none) |
| `GET  /r/{room}/api/history` | shared history, newest first, metadata only |
| `GET  /r/{room}/api/history/{id}/raw` | raw bytes (image/text) or the full e2ee envelope |
| `GET  /r/{room}/api/events` | SSE: `ready`, `clip`, `devices`, `revoked`, `: ping` every 20 s. Query: `device`, `device_id`, `platform`, `lan_url`, `meta=1`, `since=<id>` |

### Rooms and auth
* The first request to an unknown room with a token of **≥16 chars** provisions it and stores only `SHA-256(token)`. Later requests are compared in constant time; a wrong token is `401` **before the body is read**. Unknown room and wrong token are indistinguishable (`401`).
* Rooms with no subscribers and no activity for **24 h** are garbage-collected (their id and token are free again).
* Guardrails: 2,000 rooms, 24 SSE subscribers/room (a reconnecting `device_id` replaces its own stale stream), `0 ≤ Content-Length ≤ 16 MiB` checked before any body byte (`400` negative/invalid, `413` too large), 24 history items and 16 MiB history per room, 512 MiB history overall (oldest evicted), 64 MiB of POST bodies in flight at once.

### E2EE (`kind: "e2ee"`)
Body: `{"kind":"e2ee","alg":"aes-256-gcm","nonce":"…","ciphertext":"…","meta_kind":"text|image|otp", …}`.
The relay only requires a non-empty `ciphertext` string. All other fields are
passed through verbatim; the relay owns `id`, `hash`, `size_bytes`, `created_at`,
`kind`; `text`/`data_base64` are stripped so plaintext cannot ride along.
`meta=1` subscribers and `/history` get the envelope without `ciphertext`
(fetch it via `/history/{id}/raw`). `meta_kind: "otp"` (clear-text hint) makes
the clip ephemeral.

### Targeting, ephemeral, LAN signalling
* `target_device_id` / `target_device` (JSON or `X-Target-Device-Id` / `X-Target-Device`): delivered only to that device; kept out of shared history/`/clip`; `since=` catch-up is filtered the same way.
* `ephemeral: true`, `ttl_seconds`, `kind: "otp"`: broadcast immediately, **never** stored (history, raw, catch-up). The POST reply reports `delivered`.
* `lan_url` (SSE query or `X-Lan-Url`): advertised in `/devices` and the `ready`/`devices` events so peers can probe a LAN fast path. Only `http(s)://<private/CGNAT/link-local IP | *.local | *.ts.net>[:port]` is accepted (normalised, everything else silently dropped).

Differences from the LAN hub: no `/api/pair/exchange`, no owner device.

## Deployment (syd-oracle)
systemd unit `polaclip-relay.service` runs `/usr/local/bin/polaclip-relay --listen 127.0.0.1:8768`
(`Restart=always`, `MemoryMax=768M`, `LimitNOFILE=65536`, hardened sandbox). It is
loopback-only; TLS/exposure is a reverse-proxy concern (Caddy `reverse_proxy 127.0.0.1:8768`
with `flush_interval -1` for SSE), configured separately once DNS exists.

## Known residual risks
Room provisioning is open by design (anyone with a ≥16-char token can create a room, up to 2,000, reclaimed after 24 h idle); put per-IP rate limiting at the proxy if abuse appears.
