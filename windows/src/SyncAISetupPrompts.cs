using System;

namespace PolaClip
{
    public enum SyncAISetupPromptKind
    {
        VpsRelay,
        TailscaleDirect,
        AutoChoose
    }

    /// <summary>
    /// Curated English-first prompts that users can copy in one click and paste into
    /// their AI assistant (Claude Code, Codex, Cursor, OpenClaw, etc.) to set up
    /// either a private self-hosted polaclip-relay VPS or Tailscale direct mesh sync.
    /// </summary>
    public static class SyncAISetupPrompts
    {
        public const string RepoUrl = "https://github.com/CtriXin/polaclip.git";
        public const int DefaultRelayListenPort = 8768;
        public const int DefaultLanHubPort = 8766;

        public static string BuildPrompt(SyncAISetupPromptKind kind, string deviceName, string tailscaleIp)
        {
            string trimmedHost = (deviceName ?? "").Trim();
            string hostHint = trimmedHost.Length == 0 ? "this machine" : "`" + trimmedHost + "`";
            string trimmedTs = (tailscaleIp ?? "").Trim();
            string tsLine = trimmedTs.Length == 0 ? "" : "\n- Detected local Tailscale IP: `" + trimmedTs + "`";

            if (kind == SyncAISetupPromptKind.VpsRelay)
            {
                return
                    "Help me deploy a private, end-to-end encrypted (E2EE) PolaClip v3 relay server (`polaclip-relay`) on my VPS so my devices can sync clipboards across any network with no public quota limits.\n\n" +
                    "## Context\n" +
                    "- Repository: `" + RepoUrl + "` (relay source lives in `relay/`, Go 1.22+, zero external dependencies, single static binary).\n" +
                    "- Security model: `polaclip-relay` is a blind relay — clients encrypt everything with AES-256-GCM before upload; the server never sees plaintext clips.\n" +
                    "- Default relay listener: `127.0.0.1:" + DefaultRelayListenPort + "` behind a TLS reverse proxy.\n\n" +
                    "## Step 1 — Ask me for missing details first\n" +
                    "Before running remote commands, ask me only for what you don't already have:\n" +
                    "1. VPS SSH target (host/alias & user) and CPU arch if unknown.\n" +
                    "2. Domain or subdomain to expose the relay (e.g., `relay.example.com`, or subpath like `example.com/polaclip`).\n" +
                    "3. Reverse proxy preference (Caddy recommended for automatic HTTPS, or existing Nginx).\n\n" +
                    "## Step 2 — Build & install `polaclip-relay`\n" +
                    "1. Clone `" + RepoUrl + "` and build a static Linux binary matching the VPS architecture (`amd64` or `arm64`):\n" +
                    "   ```bash\n" +
                    "   cd relay\n" +
                    "   CGO_ENABLED=0 GOOS=linux GOARCH=<amd64|arm64> go build -trimpath -ldflags=\"-s -w\" -o polaclip-relay ./cmd/polaclip-relay\n" +
                    "   ```\n" +
                    "2. Install the binary to `/usr/local/bin/polaclip-relay` (`chmod 755`).\n" +
                    "3. Create `/etc/polaclip-relay` and `/var/lib/polaclip-relay`, then generate a 32-byte base64url admin token with strict `0600` permissions (required by `polaclip-relay`):\n" +
                    "   ```bash\n" +
                    "   openssl rand 32 | base64 | tr '+/' '-_' | tr -d '=\\n' > /etc/polaclip-relay/admin.token\n" +
                    "   chmod 600 /etc/polaclip-relay/admin.token\n" +
                    "   ```\n\n" +
                    "## Step 3 — Run as a systemd service (`private` profile)\n" +
                    "Create `/etc/systemd/system/polaclip-relay.service` running:\n" +
                    "```bash\n" +
                    "/usr/local/bin/polaclip-relay \\\n" +
                    "  -listen 127.0.0.1:" + DefaultRelayListenPort + " \\\n" +
                    "  -profile private \\\n" +
                    "  -admin-token-file /etc/polaclip-relay/admin.token \\\n" +
                    "  -state-file /var/lib/polaclip-relay/state.json\n" +
                    "```\n" +
                    "(Add `-base-path /polaclip` only if mounting under a subpath without stripping the prefix in the proxy.)\n" +
                    "Enable and start the service (`systemctl daemon-reload && systemctl enable --now polaclip-relay`).\n\n" +
                    "## Step 4 — Configure HTTPS reverse proxy (SSE buffering MUST be disabled)\n" +
                    "- **Caddy**: `reverse_proxy 127.0.0.1:" + DefaultRelayListenPort + " { flush_interval -1 }`\n" +
                    "- **Nginx**: include `proxy_http_version 1.1; proxy_set_header Connection \"\"; proxy_buffering off; proxy_cache off; proxy_read_timeout 3600s; client_max_body_size 20m;`.\n\n" +
                    "## Step 5 — Verify & hand back copy-ready credentials\n" +
                    "1. Verify `curl -fsS https://<my-domain>/api/health` returns JSON with `\"ok\": true`, `\"protocol\": 3`, and `\"profile\": \"private\"`.\n" +
                    "2. Return a clean summary with **Relay URL**, **Admin Token**, and next steps to paste them into PolaClip (*Settings → Cross-Device Sync → Cross-Network → Self-Hosted VPS*).";
            }

            if (kind == SyncAISetupPromptKind.TailscaleDirect)
            {
                return
                    "Help me set up Tailscale private mesh networking so PolaClip on " + hostHint + " and my other devices (Mac / Windows / iPhone / Android) can sync clipboards directly with end-to-end encryption, zero relay server, and zero quota limits.\n\n" +
                    "## Context\n" +
                    "- PolaClip has a built-in E2EE LAN Hub on TCP port `" + DefaultLanHubPort + "` (`http://<tailscale-ip-or-magicdns>:" + DefaultLanHubPort + "`)." + tsLine + "\n" +
                    "- Once devices share the same Tailscale Tailnet, PolaClip connects directly over Tailscale without any public relay server.\n\n" +
                    "## Step 1 — Check Tailscale on this host\n" +
                    "1. Check whether `tailscale` is installed and logged in (`tailscale status --json` or `tailscale ip -4`).\n" +
                    "2. If Tailscale is not installed or logged out, guide me through installing/enabling it and signing into the same Tailnet on all my devices.\n" +
                    "3. Record this host's Tailscale IPv4 (`100.x.y.z`) and MagicDNS hostname (if enabled).\n\n" +
                    "## Step 2 — Verify PolaClip LAN Hub & firewall\n" +
                    "1. Check if PolaClip's LAN Hub is listening on TCP port `" + DefaultLanHubPort + "`:\n" +
                    "   - Windows: `netstat -ano | findstr :" + DefaultLanHubPort + "`\n" +
                    "   - macOS: `lsof -nP -iTCP:" + DefaultLanHubPort + " -sTCP:LISTEN`\n" +
                    "2. If port `" + DefaultLanHubPort + "` is not listening yet, tell me to click **Start Host (LAN / Tailscale)** in PolaClip (*Settings → Cross-Device Sync*) first, then re-check.\n" +
                    "3. Verify the local firewall permits inbound TCP `" + DefaultLanHubPort + "` traffic from the Tailscale subnet (`100.64.0.0/10`) without exposing it to public networks.\n\n" +
                    "## Step 3 — Verify connectivity & output pairing instructions\n" +
                    "1. Confirm another device on the same Tailnet can reach `http://<tailscale-ip>:" + DefaultLanHubPort + "`.\n" +
                    "2. Return the copy-ready **Tailscale Direct Address** (`http://<tailscale-ip-or-magicdns>:" + DefaultLanHubPort + "`) and step-by-step instructions to paste it into PolaClip's Smart Join Box (or scan the host QR code) and approve the 6-digit verification code.";
            }

            return
                "Help me set up private, end-to-end encrypted (E2EE) cross-network clipboard sync for **PolaClip** across my devices (Mac / Windows / iPhone / Android).\n\n" +
                "## Options built into PolaClip\n" +
                "1. **Tailscale Direct Mesh (No VPS needed, unlimited traffic)**:\n" +
                "   - Uses PolaClip's built-in LAN Hub on TCP port `" + DefaultLanHubPort + "` over a private Tailnet (`http://<tailscale-ip-or-magicdns>:" + DefaultLanHubPort + "`)." + tsLine + "\n" +
                "   - Best if my host computer stays online or I already use Tailscale.\n" +
                "2. **Self-Hosted Private VPS Relay (`polaclip-relay`, always-on even when my main computer sleeps)**:\n" +
                "   - Repository: `" + RepoUrl + "` (`relay/` folder, zero-dependency Go 1.22+ single binary).\n" +
                "   - Blind E2EE relay (AES-256-GCM; server cannot read clips).\n" +
                "   - Listens on `127.0.0.1:" + DefaultRelayListenPort + "` with `-profile private -admin-token-file <0600-file> -state-file <path>`, behind HTTPS reverse proxy (Caddy `flush_interval -1` or Nginx `proxy_buffering off` for SSE), verified via `GET /api/health` (`\"protocol\": 3`).\n\n" +
                "## What to do\n" +
                "1. First check whether Tailscale is already active on " + hostHint + " (`tailscale status`), and ask me ONE short question: whether I prefer **Tailscale direct** (zero server cost) or **deploying `polaclip-relay` on my own VPS** (works even when my main computer is asleep).\n" +
                "2. Execute the chosen setup end-to-end safely, verify health/reachability, and give me the exact copy-paste address (and admin token if VPS) to paste into PolaClip's *Settings → Cross-Device Sync*.";
        }
    }
}
