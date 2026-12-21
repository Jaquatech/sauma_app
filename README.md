# Sauma

**Sauma** (`si.sauma.app`) is a native SwiftUI iPhone client and local companion bridge (`sauma-bridge`) by **Jan Romppanen** for controlling coding agents running on your own Mac, Windows, or Linux computer.

- **Universal Agent Client Protocol (ACP):** Antigravity Desktop & CLI (`agy acp`), Claude Code (`@agentclientprotocol/claude-agent-acp`), Codex (`@zed-industries/codex-acp`), Gemini CLI (`@google/gemini-cli --acp`), and OpenCode (`opencode-ai acp`).
- **One-Scan Terminal QR Pairing:** `sauma-bridge` prints a short-lived `sauma://pair?v=1&...` QR code verified with a SHA-256 server fingerprint.
- **SQLite Delta Sync:** Backed by Node's built-in `node:sqlite` (`sauma-sync.sqlite`) with monotonic `seq` events and bottom-anchored SwiftUI chat scrolling (no scroll jumps during streaming).
- **Zero-Cloud Privacy:** Direct device-to-computer connection over LAN, Tailscale, or Cloudflare Tunnel. Non-secret host settings stay on-device (`Application Support/SaumaVault/`), pairing tokens stay in the **iOS Keychain**, and everything can be cleared anytime via **Settings → Privacy & Reset → Remove All Settings**.
- **Website & Privacy Policy:** https://sauma.si · https://sauma.si/privacy

## Quick Start

### 1. Start the local bridge on your computer
```bash
npm start
# or once published:
npx -y sauma-bridge
```

### 2. Pair your iPhone
Open **Sauma** on your iPhone, tap **Connect Computer (Scan QR)**, and scan the QR code printed in your terminal.

Away from home or office, use **Tailscale** or a **Cloudflare Tunnel**.

### 3. Try without a computer (Demo Mode)
Tap **Try Demo Mode** on the Welcome screen to explore multi-agent sessions, collapsed tool cards, and markdown rendering completely offline.

## Tests

```bash
# Companion bridge (QR, pairing exchange, SQLite delta sync, mock ACP JSON-RPC, live LS)
npm test

# Swift core tests on macOS (Apple Silicon)
cd ios
SAUMA_MAC_RUNNER=1 swift run SaumaCoreSelfTest
```

## Acknowledgements

- Feature inspiration: [antigravity-android](https://github.com/werdio325-png/antigravity-android) by `@werdio325-png`
- Protocol standard: [Agent Client Protocol (ACP)](https://agentclientprotocol.com)
- Remote Control UX patterns: [Antigravity Remote Control](https://antigravity.google/docs/remote-control/)

## Publisher

**Jan Romppanen** · https://sauma.si
