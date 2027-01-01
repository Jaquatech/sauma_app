# Sauma

**Sauma** (`si.sauma.app`) is a native SwiftUI **iPhone, iPad, and Apple Watch** client and MIT-licensed local companion bridge (`sauma-bridge`) by **Jan Romppanen** for controlling coding and desktop agents running on your own Mac, Windows, or Linux computer.

- **App Store:** https://apps.apple.com/app/sauma/id6850374668
- **Website & Privacy Policy:** https://sauma.si · https://sauma.si/privacy
- **Apple Watch Companion (`watchOS 11+`):** Pick an agent and project on your wrist, dictate messages (say *"send"* or *"lähetä"* to submit hands-free), and listen to spoken replies with customizable voice gender, language, pitch, and speed.
- **Stuck Agent Alerts & Remote Stop:** Configurable inactivity watchdog (`30s` – `5m`, synced across iPhone, iPad, iOS System Settings, and Apple Watch) alerts you if a running agent stops producing output, with one-tap remote **Stop** for ACP & Claude CLI turns.
- **One-Scan Terminal QR Pairing:** `sauma-bridge` prints a short-lived `sauma://pair?v=1&...` QR code verified with a SHA-256 server fingerprint (reprint anytime via `npx -y github:Jaquatech/sauma_app -qr`).
- **SQLite Delta Sync:** Backed by Node's built-in `node:sqlite` (`sauma-sync.sqlite`) with monotonic `seq` events and bottom-anchored SwiftUI chat scrolling (no scroll jumps during streaming).
- **Zero-Cloud Privacy:** Direct device-to-computer connection over LAN, Tailscale, or Cloudflare Tunnel. Non-secret host settings stay on-device (`Application Support/SaumaVault/`), pairing tokens stay in the **iOS Keychain**, and everything can be cleared anytime via **Settings → Privacy & Reset → Remove All Settings**.

## Quick Start

### Option A — Run instantly via `npx` (Node.js 20+)

```bash
npx -y github:Jaquatech/sauma_app
```

Scan the printed QR code inside **Sauma** on your iPhone via **Connect Computer (Scan QR)**.

Lost the QR code or pairing another device while the bridge is already running? Reprint it anytime without restarting:

```bash
npx -y github:Jaquatech/sauma_app -qr
```

*(You can also open **http://127.0.0.1:8787** in a browser on that computer.)*

### Option B — Auto-start inside Antigravity Desktop (Plugin Sidecar)

Installing the Antigravity plugin sidecar runs `sauma-bridge` automatically alongside Antigravity Desktop with `--as-user` bubble sync so messages sent from your iPhone appear as real user bubbles on desktop.

```bash
git clone https://github.com/Jaquatech/sauma_app.git
cd sauma_app
```

**Windows (PowerShell):**
```powershell
powershell -ExecutionPolicy Bypass -File scripts/install-sidecar.ps1
```

**macOS / Linux:**
```bash
bash scripts/install-sidecar.sh
```

Then open **http://127.0.0.1:8787** on your computer to view the localhost-only pairing QR code.

### Try without a computer (Demo Mode)

Tap **Try Demo Mode** on the Welcome screen to explore multi-agent sessions, collapsed tool cards, and markdown rendering completely offline.

## Supported Environments

`sauma-bridge` automatically detects which agents are installed on your computer and shows only available ones in the iPhone app.

| Environment | What works | Setup |
| --- | --- | --- |
| **Antigravity Desktop** | Live two-way thread sync & visible `--as-user` bubbles via Plugin Sidecar | Run `install-sidecar.ps1` (Windows) or `install-sidecar.sh` (macOS/Linux) |
| **Antigravity CLI** | Headless ACP sessions over stdio | `agy acp` (auto-detected if `agy` is on `PATH`) |
| **Claude Desktop & Claude Code** | Auto-discovers `~/.claude/projects` & Claude Desktop titles; live replies via ACP | `npm i -g @anthropic-ai/claude-code && claude` (auto-bridged via `@agentclientprotocol/claude-agent-acp`) |
| **Grok Bot Desktop** | Reads Bots & transcripts from local `sand-client-persistence`; live replies & attachments | `npm i -g grokbot-bridge` |
| **OpenAI Codex** | Local repo sessions & streaming diffs via ACP | `npm i -g @openai/codex && codex` (auto-bridged via `@zed-industries/codex-acp`) |
| **Gemini CLI** | ACP stdio JSON-RPC streaming | `npm i -g @google/gemini-cli` (`gemini --acp`) |
| **GitHub Copilot CLI** | ACP stdio JSON-RPC streaming | `npm i -g @github/copilot && copilot login` (`copilot --acp`) |
| **OpenCode** | ACP stdio JSON-RPC streaming | `npm i -g opencode-ai` (`opencode acp`) |

## Remote Access (Away from Home)

- **Tailscale (Recommended):** Install Tailscale on your computer and iPhone. `sauma-bridge` automatically detects and prioritizes your `100.x.y.z` Tailscale IP in the pairing QR code.
- **Cloudflare Tunnel:** Expose `http://127.0.0.1:8787` securely over HTTPS with zero open router ports.

## Tests

```bash
# Companion bridge (QR, pairing exchange, SQLite delta sync, mock ACP JSON-RPC, Claude & Grok Bot stores)
npm test

# Swift core tests on macOS (Apple Silicon)
cd ios
SAUMA_MAC_RUNNER=1 swift run SaumaCoreSelfTest
```

## Acknowledgements

- Feature inspiration: [antigravity-android](https://github.com/werdio325-png/antigravity-android) by `@werdio325-png`
- Protocol standard: [Agent Client Protocol (ACP)](https://agentclientprotocol.com)
- Remote Control UX patterns: [Antigravity Remote Control](https://antigravity.google/docs/remote-control/)

## License & Publisher

MIT License for `sauma-bridge` · Published by **Jan Romppanen** · https://sauma.si
