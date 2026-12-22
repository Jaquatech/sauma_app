#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PLUGIN_SRC="$REPO_ROOT/plugin"
PLUGIN_DEST="$HOME/.gemini/config/plugins/sauma"
LEGACY_SIDECAR_DIR="$HOME/.gemini/config/sidecars/sauma-bridge"

if [ -d "$LEGACY_SIDECAR_DIR" ]; then
  rm -rf "$LEGACY_SIDECAR_DIR"
  echo "Removed legacy global sidecar directory: $LEGACY_SIDECAR_DIR"
fi

mkdir -p "$PLUGIN_DEST/assets" "$PLUGIN_DEST/skills/sauma" "$PLUGIN_DEST/sidecars/sauma-bridge"

cp "$PLUGIN_SRC/plugin.json" "$PLUGIN_DEST/plugin.json"
cp "$PLUGIN_SRC/README.md" "$PLUGIN_DEST/README.md"
cp "$PLUGIN_SRC/skills/sauma/SKILL.md" "$PLUGIN_DEST/skills/sauma/SKILL.md"

if [ -f "$REPO_ROOT/assets/icon.png" ]; then
  cp "$REPO_ROOT/assets/icon.png" "$PLUGIN_DEST/assets/logo.png"
fi

NODE_BIN="$(command -v node || echo node)"
cat > "$PLUGIN_DEST/sidecars/sauma-bridge/sidecar.json" <<EOF
{
  "display_name": "Sauma Bridge",
  "description": "Local HTTP/SSE + Claude, Grok Bot, Copilot & ACP companion daemon on port 8787 for Sauma iOS.",
  "command": "$NODE_BIN",
  "args": [
    "$REPO_ROOT/server/src/index.mjs",
    "--no-qr"
  ],
  "env": {
    "SAUMA_DATA_DIR": "$REPO_ROOT/data"
  },
  "restart_policy": "always"
}
EOF

echo "Installed Sauma plugin sidecar to: $PLUGIN_DEST"
echo ""
echo "Next steps:"
echo "  1. Open Antigravity Desktop -> Plugins -> Installed -> Sauma."
echo "  2. Sauma Bridge runs automatically on port 8787 with --as-user bubble sync."
echo "  3. Visit http://127.0.0.1:8787 on this computer to view the pairing QR code."
echo "  4. Auth token & fingerprint remain in: $REPO_ROOT/data/bridge-config.json"
