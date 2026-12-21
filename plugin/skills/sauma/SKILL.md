---
name: sauma
description: Check status, pairing QR code, and detected ACP agents for the local Sauma Bridge plugin sidecar running on port 8787.
---

# Sauma Bridge Helper

The **Sauma** plugin runs the local `sauma-bridge` HTTP/SSE + ACP companion daemon on port `8787` as a managed sidecar (`sauma/sauma-bridge`).

- **Health check:** `GET http://127.0.0.1:8787/api/ping`
- **Authenticated status:** `GET http://127.0.0.1:8787/api/status` (using `authToken` from `C:\Tools\sauma_app\data\bridge-config.json`; confirms `sidecarMode: true` and `lsConnected: true`).
- **Pairing QR page (localhost only):** Open `http://127.0.0.1:8787` in a browser on this computer to scan the QR code with the Sauma iPhone app (`si.sauma.app`).
- **Manage plugin:** Open `[Sauma](customization://sauma)` in Antigravity Desktop to enable, disable, or inspect the plugin.
