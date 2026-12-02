import Foundation

/// Curated English-first prompts that users can copy in one click and paste into
/// their AI assistant (Claude Code, Codex, Cursor, OpenClaw, etc.) to set up
/// either a private self-hosted `polaclip-relay` VPS or Tailscale direct mesh sync.
enum SyncAISetupPromptKind: String, CaseIterable, Identifiable {
    case vpsRelay
    case tailscaleDirect
    case autoChoose

    var id: String { rawValue }

    var buttonTitle: String {
        switch self {
        case .vpsRelay: return L10n.tr("一键复制给 AI 部署 VPS (EN)")
        case .tailscaleDirect: return L10n.tr("一键复制给 AI 配 Tailscale (EN)")
        case .autoChoose: return L10n.tr("一键复制通用 AI 配置 Prompt (EN)")
        }
    }

    var shortLabel: String {
        switch self {
        case .vpsRelay: return L10n.tr("VPS 私有中继")
        case .tailscaleDirect: return L10n.tr("Tailscale 内网直连")
        case .autoChoose: return L10n.tr("AI 智能选型（VPS / Tailscale）")
        }
    }
}

enum SyncAISetupPrompts {
    static let repoURL = "https://github.com/CtriXin/polaclip.git"
    static let defaultRelayListenPort = 8768
    static let defaultLanHubPort = 8766

    /// Generates an English-first, self-contained, executable prompt for an AI assistant.
    static func prompt(
        for kind: SyncAISetupPromptKind,
        deviceName: String? = nil,
        tailscaleIP: String? = nil
    ) -> String {
        let hostHint: String = {
            let trimmed = (deviceName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "this machine" : "`\(trimmed)`"
        }()
        let tsHint: String = {
            let trimmed = (tailscaleIP ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "" : "\n- Detected local Tailscale IP: `\(trimmed)`"
        }()

        switch kind {
        case .vpsRelay:
            return """
            Help me deploy a private, end-to-end encrypted (E2EE) PolaClip v3 relay server (`polaclip-relay`) on my VPS so my devices can sync clipboards across any network with no public quota limits.

            ## Context
            - Repository: `\(repoURL)` (relay source lives in `relay/`, Go 1.22+, zero external dependencies, single static binary).
            - Security model: `polaclip-relay` is a blind relay — clients encrypt everything with AES-256-GCM before upload; the server never sees plaintext clips.
            - Default relay listener: `127.0.0.1:\(defaultRelayListenPort)` behind a TLS reverse proxy.

            ## Step 1 — Ask me for missing details first
            Before running remote commands, ask me only for what you don't already have:
            1. VPS SSH target (host/alias & user) and CPU arch if unknown.
            2. Domain or subdomain to expose the relay (e.g., `relay.example.com`, or subpath like `example.com/polaclip`).
            3. Reverse proxy preference (Caddy recommended for automatic HTTPS, or existing Nginx).

            ## Step 2 — Build & install `polaclip-relay`
            1. Clone `\(repoURL)` (or update an existing checkout) and build a static Linux binary matching the VPS architecture (`amd64` or `arm64`):
               ```bash
               cd relay
               CGO_ENABLED=0 GOOS=linux GOARCH=<amd64|arm64> go build -trimpath -ldflags="-s -w" -o polaclip-relay ./cmd/polaclip-relay
               ```
            2. Install the binary to `/usr/local/bin/polaclip-relay` (`chmod 755`).
            3. Create `/etc/polaclip-relay` and `/var/lib/polaclip-relay`, then generate a 32-byte base64url admin token with strict `0600` permissions (required by `polaclip-relay`):
               ```bash
               openssl rand 32 | base64 | tr '+/' '-_' | tr -d '=\\n' > /etc/polaclip-relay/admin.token
               chmod 600 /etc/polaclip-relay/admin.token
               ```

            ## Step 3 — Run as a systemd service (`private` profile)
            Create `/etc/systemd/system/polaclip-relay.service` running:
            ```bash
            /usr/local/bin/polaclip-relay \\
              -listen 127.0.0.1:\(defaultRelayListenPort) \\
              -profile private \\
              -admin-token-file /etc/polaclip-relay/admin.token \\
              -state-file /var/lib/polaclip-relay/state.json
            ```
            (Add `-base-path /polaclip` only if mounting under a subpath without stripping the prefix in the proxy.)
            Enable and start the service (`systemctl daemon-reload && systemctl enable --now polaclip-relay`).

            ## Step 4 — Configure HTTPS reverse proxy (SSE buffering MUST be disabled)
            - **Caddy**:
              ```caddy
              relay.example.com {
                  reverse_proxy 127.0.0.1:\(defaultRelayListenPort) {
                      flush_interval -1
                  }
              }
              ```
            - **Nginx**: include `proxy_http_version 1.1; proxy_set_header Connection ""; proxy_buffering off; proxy_cache off; proxy_read_timeout 3600s; client_max_body_size 20m;`.

            ## Step 5 — Verify & hand back copy-ready credentials
            1. Verify `curl -fsS https://<my-domain>/api/health` returns JSON with `"ok": true`, `"protocol": 3`, and `"profile": "private"`.
            2. Return a clean summary with:
               - **Relay URL**: `https://<my-domain>`
               - **Admin Token**: contents of `/etc/polaclip-relay/admin.token` (remind me to keep it private)
               - **Next step in PolaClip**: Open *Settings → Cross-Device Sync → Cross-Network → Self-Hosted VPS*, paste the Relay URL and Admin Token, click **Create Group**, then click **Add Device** to scan the QR code or enter the 8-char short code on other devices.
            """

        case .tailscaleDirect:
            return """
            Help me set up Tailscale private mesh networking so PolaClip on \(hostHint) and my other devices (Mac / Windows / iPhone / Android) can sync clipboards directly with end-to-end encryption, zero relay server, and zero quota limits.

            ## Context
            - PolaClip has a built-in E2EE LAN Hub on TCP port `\(defaultLanHubPort)` (`http://<tailscale-ip-or-magicdns>:\(defaultLanHubPort)`).\(tsHint)
            - Once devices share the same Tailscale Tailnet, PolaClip connects directly over Tailscale without any public relay server.

            ## Step 1 — Check Tailscale on this host
            1. Check whether `tailscale` is installed and logged in (`tailscale status --json` or `tailscale ip -4`).
            2. If Tailscale is not installed or logged out, guide me through installing/enabling it and signing into the same Tailnet on all my devices.
            3. Record this host's Tailscale IPv4 (`100.x.y.z`) and MagicDNS hostname (if enabled).

            ## Step 2 — Verify PolaClip LAN Hub & firewall
            1. Check if PolaClip's LAN Hub is listening on TCP port `\(defaultLanHubPort)`:
               - macOS: `lsof -nP -iTCP:\(defaultLanHubPort) -sTCP:LISTEN`
               - Windows: `netstat -ano | findstr :\(defaultLanHubPort)`
            2. If port `\(defaultLanHubPort)` is not listening yet, tell me to click **Start Host (LAN / Tailscale)** in PolaClip (*Settings → Cross-Device Sync*) first, then re-check.
            3. Verify the local firewall permits inbound TCP `\(defaultLanHubPort)` traffic from the Tailscale subnet (`100.64.0.0/10`) without exposing port `\(defaultLanHubPort)` to public networks.

            ## Step 3 — Verify connectivity & output pairing instructions
            1. Confirm another device on the same Tailnet can reach `http://<tailscale-ip>:\(defaultLanHubPort)`.
            2. Output a clean, copy-ready summary:
               - **Tailscale Direct Address**: `http://<tailscale-ip-or-magicdns>:\(defaultLanHubPort)`
               - **How to pair another computer**: Open PolaClip → *Settings → Cross-Device Sync* → paste the Tailscale Direct Address into the **Smart Join Box**, then approve the 6-digit verification code on \(hostHint).
               - **How to pair a phone (iOS / Android)**: Ensure Tailscale is active on the phone, open PolaClip on \(hostHint) → click **Add Device**, scan the QR code, and approve the 6-digit verification code.
            """

        case .autoChoose:
            return """
            Help me set up private, end-to-end encrypted (E2EE) cross-network clipboard sync for **PolaClip** across my devices (Mac / Windows / iPhone / Android).

            ## Options built into PolaClip
            1. **Tailscale Direct Mesh (No VPS needed, unlimited traffic)**:
               - Uses PolaClip's built-in LAN Hub on TCP port `\(defaultLanHubPort)` over a private Tailnet (`http://<tailscale-ip-or-magicdns>:\(defaultLanHubPort)`).\(tsHint)
               - Best if my host computer stays online or I already use Tailscale.
            2. **Self-Hosted Private VPS Relay (`polaclip-relay`, always-on even when my main Mac sleeps)**:
               - Repository: `\(repoURL)` (`relay/` folder, zero-dependency Go 1.22+ single binary).
               - Blind E2EE relay (AES-256-GCM; server cannot read clips).
               - Listens on `127.0.0.1:\(defaultRelayListenPort)` with `-profile private -admin-token-file <0600-file> -state-file <path>`, behind HTTPS reverse proxy (Caddy `flush_interval -1` or Nginx `proxy_buffering off` for SSE), verified via `GET /api/health` (`"protocol": 3`).

            ## What to do
            1. First check whether Tailscale is already active on \(hostHint) (`tailscale status`), and ask me ONE short question: whether I prefer **Tailscale direct** (zero server cost) or **deploying `polaclip-relay` on my own VPS** (works even when my main Mac is asleep).
            2. Execute the chosen setup end-to-end safely, verify health/reachability, and give me the exact copy-paste address (and admin token if VPS) to paste into PolaClip's *Settings → Cross-Device Sync*.
            """
        }
    }
}
