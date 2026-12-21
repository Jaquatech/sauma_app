# Antigravity Native iPhone App (`xtool`) + Companion Bridge

A native SwiftUI iPhone app (built with [`xtool`](https://xtool.sh/documentation/xtool/)) and zero-dependency Node.js companion bridge that lets you connect from your iPhone to the Antigravity instance running on your PC when you're away from home or the office — no mobile browser required.

---

## Install on Your iPhone (No App Store Required)

Repository: **<https://github.com/Jaquatech/antigravity-iphone>**

### Option 1: Wireless Install + Automatic Updates (Recommended — SideStore / AltStore)

1. Install **[SideStore](https://sidestore.io)** (recommended — refreshes over Wi-Fi/VPN without needing a PC plugged in) or **[AltStore](https://altstore.io)** once on your iPhone.
2. Open SideStore/AltStore → **Sources** → **`+`** and paste this source URL:
   ```text
   https://raw.githubusercontent.com/Jaquatech/antigravity-iphone/main/altstore-source.json
   ```
   *(Or tap this one-tap link on your iPhone: `altstore://source?url=https%3A%2F%2Fraw.githubusercontent.com%2FJaquatech%2Fantigravity-iphone%2Fmain%2Faltstore-source.json`)*
3. Tap **Antigravity** → **Install**.
4. Whenever a new release tag (`v*`) is pushed to GitHub, GitHub Actions builds a fresh `AntigravityMobile.ipa` and updates `altstore-source.json` automatically — SideStore/AltStore and the app's built-in **GitHub Updates** banner notify you to update wirelessly.

### Option 2: Direct `.ipa` Sideload from GitHub Releases

1. Download **`AntigravityMobile.ipa`** from the [latest GitHub Release](https://github.com/Jaquatech/antigravity-iphone/releases/latest).
2. Install it onto your iPhone using **Sideloadly** (Windows/macOS), **Feather**, or **`xtool install AntigravityMobile.ipa`**.
3. On iPhone: enable **Developer Mode** under **Settings → Privacy & Security** and trust your signing certificate under **General → VPN & Device Management**.

### Option 3: Build & Deploy Directly from Source (`xtool`)

- **macOS:** Install Xcode.app once, `brew install xtool-org/tap/xtool`, run `xtool setup`, plug in your iPhone, and run `cd ios && xtool dev`.
- **Windows (WSL2) / Linux:** Follow the [xtool Linux/Windows guide](https://xtool.sh/documentation/xtool/installation-linux) (Swift 6+ + Darwin SDK + `usbipd`), then run `cd ios && xtool dev`.

> **Signing note:** A **free Apple ID** signs apps for **7 days** (SideStore auto-refreshes wirelessly; `xtool dev` re-signs over USB). A **paid Apple Developer account (\$99/yr)** signs for **1 year** and unlocks APNs Push Notifications.

---

## Start the Companion Bridge on Your PC

### Option A: Run manually

```powershell
cd server
npm start
```

On first run, the bridge generates and persists an auth token in `data/bridge-config.json` and prints your reachable URLs and `antigravity://pair?...` pairing link.

To disable remote shell execution from the app's Terminal tab:

```powershell
$env:AG_DISABLE_EXEC = "1"
npm start
```

### Option B: Auto-run inside Antigravity (Sidecar)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\install-sidecar.ps1
```

Then open **Antigravity App → Automations** and enable **Antigravity iPhone Bridge**.

### Connect Away From Home/Office

Never expose port `8787` directly to the public internet. Use one of:

- **Tailscale (Recommended — zero open ports):** Install Tailscale on your PC and iPhone, then connect to `http://<your-pc-tailscale-ip>:8787`.
- **Cloudflare Tunnel:** Run `cloudflared tunnel --url http://127.0.0.1:8787` and connect to `https://<your-tunnel-url>`.

---

## Local Settings Copy & One-Tap Complete Wipe

- **Local Settings Vault:** Whenever you connect (or tap **Sync Settings from Machine to Phone**), non-secret host metadata (machine info, active LS instances, project catalog, supported models, and GitHub update repo) is copied locally into `Application Support/AntigravityLocalVault/host-settings.json`. Auth tokens stay protected in the **iOS Keychain**. Full JSON **Export / Import Backup** is available in **Settings**.
- **Remove All Settings from Phone:** Inside **Settings → Privacy & Reset**, tapping **"Remove All Antigravity Settings from This iPhone"** permanently wipes every Keychain token, `UserDefaults` preference, local vault file, cached response, and temporary voice recording from your phone — leaving your PC and chats untouched.

---

## Design References & Credits

- **Feature & Mobile IDE Reference:** **[werdio325-png/antigravity-android](https://github.com/werdio325-png/antigravity-android)** by **[@werdio325-png](https://github.com/werdio325-png)** (Apache 2.0).
- **Remote Control Workflow Reference:** [Google Antigravity Remote Control Docs](https://antigravity.google/docs/remote-control/) (instance switching, handoff URLs, live stream sync, and quick plan steering).
- **UI & Typography Reference:** [Claude by Anthropic (iOS)](https://apps.apple.com/us/app/claude-by-anthropic/id6473753684) (warm editorial palette, slide-out sidebar, serif reading toggle, inline new-chat canvas, and floating chin composer).

> **Architectural note:** On Android, `antigravity-android` runs the ARM64 `language_server` binary directly inside Bionic/Glibc userspace. Because iOS app sandboxing prohibits running desktop `language_server` binaries locally, **`antigravity-iphone`** pairs a 100% native `xtool`-built SwiftUI client with a lightweight companion bridge / sidecar running on your Antigravity PC.

### Feature Parity & Reference Table (`antigravity-android` → `antigravity-iphone`)

| Capability | `antigravity-android` Reference | `antigravity-iphone` Implementation |
| :--- | :--- | :--- |
| **Native Splash & Startup Recovery** | `NativeSplashDotsView` + error `Copy Logs` / `Save Logs` | [`SplashDotsView.swift`](ios/Sources/AntigravityMobile/SplashDotsView.swift) |
| **Theme Engine & Editorial Typography** | `ThemeController` / `theme_sync.js` / monochrome `Eza` | [`ClaudeTheme.swift`](ios/Sources/AntigravityMobile/ClaudeTheme.swift) (`System`/`Light`/`Dark` + optional serif replies) |
| **Desktop Mode Toggle** | `DesktopModePrefs` / `ag_desktop_mode` | Persistent sidebar + chat + side-by-side Workspace Inspector |
| **Touch Model & Effort Selector** | `touch_model_menu.js` | [`TouchModelMenuSheet.swift`](ios/Sources/AntigravityMobile/TouchModelMenuSheet.swift) |
| **Workspace File Explorer** | `AppFileProvider` + canonical `PathSafety` | `GET /api/projects/:id/files` & `/file` (`fs.realpathSync` guard) |
| **Git Diff Inspector** | `diff_worker.js` | `GET /api/projects/:id/diff` + color-coded unified diff viewer |
| **Remote Project Shell / Terminal** | `ExecHandler` / PTY shell | `POST /api/projects/:id/exec` + Terminal tab (`AG_DISABLE_EXEC=1` disables) |
| **Photos, Camera, Files & 16 kHz Voice Notes** | `AssetPicker` + `audio_processor.js` (16 kHz PCM) | `PhotosPicker`, iOS Camera, `.fileImporter`, and 16 kHz AAC [`VoiceNoteRecorderSheet.swift`](ios/Sources/AntigravityMobile/VoiceNoteRecorderSheet.swift) |
| **Task Completion Alerts & Haptics** | `NotificationHandler` + `DeviceHandler.vibrate` | [`NotificationFeedbackManager.swift`](ios/Sources/AntigravityMobile/NotificationFeedbackManager.swift) |
| **Flight Recorder Logs & Telemetry** | `LogRingBuffer`, `LogRedactor`, `DeviceHandler` | [`diagnostics.mjs`](server/src/diagnostics.mjs) + [`SettingsAndDiagnosticsSheet.swift`](ios/Sources/AntigravityMobile/SettingsAndDiagnosticsSheet.swift) |

---

## Companion Bridge API (`server/`)

All `/api/*` endpoints except `/api/ping` require `Authorization: Bearer <token>` (or `?token=<token>` for SSE / `AsyncImage`).

| Method & Path | Purpose |
| :--- | :--- |
| `GET /api/ping` | Unauthenticated discovery & machine name check |
| `GET /api/status` | Bridge & live Antigravity Language Server status |
| `GET /api/pairing` | Reachable LAN/Tailscale URLs, token, and `antigravity://pair?...` URI |
| `GET /api/instances` | List all live Antigravity LS instances |
| `POST /api/instances/select` | Switch active Antigravity LS instance on host |
| `GET /api/host-settings` | Portable non-secret snapshot to copy locally onto the phone |
| `GET /api/diagnostics` | Host CPU/RAM/OS telemetry, redacted logs, and command history |
| `GET /api/projects` | Antigravity projects from `~/.gemini/config/projects/*.json` |
| `GET /api/projects/:id/files?path=` | Safe workspace directory listing |
| `GET /api/projects/:id/file?path=` | Safe source file preview (up to 512 KB, binary-aware) |
| `GET /api/projects/:id/diff` | Git branch, changed file stats, and unified diff |
| `POST /api/projects/:id/exec` | Execute command in project directory (disable via `AG_DISABLE_EXEC=1`) |
| `GET /api/conversations` | List conversations |
| `POST /api/conversations` | Create a new chat for a project with optional model & attachments |
| `GET /api/conversations/:id` | Full parsed conversation history, thinking/tool calls, and artifacts |
| `PATCH /api/conversations/:id` | Rename, pin, star, or archive a conversation |
| `DELETE /api/conversations/:id` | Permanently delete a conversation |
| `POST /api/conversations/:id/messages` | Send follow-up user turn via `agentapi send-message --as-user` |
| `GET /api/conversations/:id/stream` | Live Server-Sent Events (`snapshot`) stream |
| `GET /api/conversations/:id/artifacts/:name` | Download/view an agent artifact |
| `POST /api/attachments` | Upload attachment via JSON base64 (up to 50 MB) |
| `POST /api/attachments/raw` | Streaming binary attachment upload (`X-Filename` header) |
| `GET /api/attachments/:id` | Serve uploaded attachment preview |

---

## License

Apache License 2.0 — see [LICENSE](LICENSE).
