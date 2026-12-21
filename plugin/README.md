# Sauma

Runs the local **Sauma Bridge** companion daemon (`sauma-bridge`) automatically in the background alongside Antigravity Desktop.

- **Sidecar:** `sauma/sauma-bridge` listening on port `8787`
- **Desktop Bubble Sync:** Runs as an official Antigravity plugin sidecar, enabling `agentapi send-message --as-user` so messages sent from the Sauma iPhone app (`si.sauma.app`) appear as visible user bubbles in Antigravity Desktop.
- **Local Pairing QR:** Open `http://127.0.0.1:8787` on this computer to view the pairing QR code (restricted to localhost).
- **Manage:** Toggle on or off under **Plugins → Installed → Sauma**.
