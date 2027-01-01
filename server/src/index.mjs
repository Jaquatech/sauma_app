#!/usr/bin/env node
import { loadConfig, getLanAddresses } from "./config.mjs";
import { AntigravityLSClient } from "./lsClient.mjs";
import { AttachmentStore } from "./attachments.mjs";
import { PairingManager } from "./pairing.mjs";
import { renderQrTerminal } from "./qr.mjs";
import { SaumaSyncDB } from "./syncDb.mjs";
import { AcpManager, detectAgents } from "./acpAdapter.mjs";
import { ClaudeStore } from "./claudeStore.mjs";
import { GrokbotStore } from "./grokbotStore.mjs";
import { LogRingBuffer, CommandHistory } from "./diagnostics.mjs";
import { createBridgeServer } from "./httpServer.mjs";
import { refreshTailscaleStatus, buildPairingHosts } from "./tailscale.mjs";

const args = process.argv.slice(2);
if (args.includes("--help") || args.includes("-h")) {
  console.log(`Sauma Bridge v1.2.2 — Universal ACP & Local Companion Bridge for Sauma iOS

Usage:
  sauma-bridge [options]

Options:
  --port <number>   Override listen port (default: 8787)
  --host <addr>     Override bind host (default: 0.0.0.0)
  --no-qr           Do not print terminal QR code on startup
  --generate-qr     Print a fresh pairing QR code (queries running bridge if already active)
  --qr              Short alias for --generate-qr (also accepts -generate-qr)
  -h, --help        Show this help message
`);
  process.exit(0);
}

const overrides = {};
for (let i = 0; i < args.length; i++) {
  if (args[i] === "--port" && args[i + 1]) overrides.port = Number(args[++i]);
  if (args[i] === "--host" && args[i + 1]) overrides.host = String(args[++i]);
}
const showQr = !args.includes("--no-qr");
const QR_FLAGS = new Set([
  "--generate-qr",
  "-generate-qr",
  "--qr",
  "-qr",
  "--print-qr",
  "-print-qr",
  "qr",
  "generate-qr",
]);
const qrRequested = args.some((a) => QR_FLAGS.has(a));

async function tryPrintRunningBridgeQr(port) {
  const localBase = `http://127.0.0.1:${port}`;
  let ping;
  try {
    const res = await fetch(`${localBase}/api/ping`, {
      signal: AbortSignal.timeout(1500),
    });
    if (!res.ok) return false;
    ping = await res.json();
  } catch {
    return false;
  }
  if (!ping || ping.service !== "sauma-bridge") return false;

  let pairingUri = "";
  let machineName = ping.machineName || "Sauma Host";
  let fingerprint = ping.serverFingerprint || "";

  try {
    const infoRes = await fetch(`${localBase}/pair/info`, {
      signal: AbortSignal.timeout(1500),
    });
    if (infoRes.ok) {
      const info = await infoRes.json();
      pairingUri = info.pairingUri || "";
      machineName = info.machineName || machineName;
      fingerprint = info.serverFingerprint || fingerprint;
    } else if (infoRes.status === 404) {
      const htmlRes = await fetch(`${localBase}/`, {
        signal: AbortSignal.timeout(1500),
      });
      if (htmlRes.ok) {
        const html = await htmlRes.text();
        const match = html.match(/<code class="uri">([^<]+)<\/code>/i);
        if (match) {
          pairingUri = match[1].replace(/&amp;/g, "&");
        }
      }
    }
  } catch {
    // Fall through cleanly if info endpoint is unreachable
  }

  if (!pairingUri) {
    console.log(`Sauma Bridge is already running on port ${port} (${machineName}).`);
    console.log(`Open ${localBase} on this computer to view the pairing QR code.`);
    return true;
  }

  // Upgrade older pre-1.2.2 sidecar URIs that picked link-local 169.254.x while Tailscale is stopped.
  try {
    const parsed = new URL(pairingUri);
    const currentHost = parsed.searchParams.get("host") || "";
    if (/^169\.254\./.test(currentHost)) {
      const tailscale = await refreshTailscaleStatus();
      const hosts = buildPairingHosts(getLanAddresses(), tailscale);
      if (hosts.primary && !/^169\.254\./.test(hosts.primary)) {
        parsed.searchParams.set("host", hosts.primary);
        if (hosts.alternates && hosts.alternates.length > 0) {
          parsed.searchParams.set("alt", hosts.alternates.join(","));
        } else {
          parsed.searchParams.delete("alt");
        }
        pairingUri = parsed.toString();
      }
    }
  } catch {
    // Keep original pairingUri if URL rewrite fails
  }

  console.log("=========================================================");
  console.log(` Sauma Bridge is already running on port ${port}`);
  console.log("=========================================================");
  console.log(` Machine:     ${machineName}`);
  if (fingerprint) console.log(` Fingerprint: ${fingerprint}`);
  console.log(` Web QR Page: ${localBase}`);
  console.log(` Pairing URI: ${pairingUri}`);
  console.log("\n Scan this QR code in the Sauma iPhone app:\n");
  try {
    console.log(renderQrTerminal(pairingUri));
  } catch (err) {
    console.warn(` (QR render skipped: ${err.message})`);
  }
  console.log("\n=========================================================");
  return true;
}

const config = loadConfig(overrides);
if ((qrRequested || showQr) && (await tryPrintRunningBridgeQr(config.port))) {
  process.exit(0);
}
const lsClient = new AntigravityLSClient();
const attachmentStore = new AttachmentStore(config.attachmentsDir);
const logBuffer = new LogRingBuffer();
const commandHistory = new CommandHistory();
const syncDb = await new SaumaSyncDB(config.syncDbPath).init();
const pairingManager = new PairingManager(config);
const acpManager = new AcpManager({ syncDb, logBuffer });
const claudeStore = new ClaudeStore({
  logBuffer,
  annotationsPath: `${config.dataDir}/claude-annotations.json`,
});
const grokbotStore = new GrokbotStore({ logBuffer });

const server = createBridgeServer({
  config,
  lsClient,
  attachmentStore,
  pairingManager,
  syncDb,
  acpManager,
  claudeStore,
  grokbotStore,
  logBuffer,
  commandHistory,
});

server.on("error", async (err) => {
  if (err?.code === "EADDRINUSE") {
    acpManager.shutdown();
    claudeStore.shutdown();
    syncDb.close();
    if (await tryPrintRunningBridgeQr(config.port)) {
      process.exit(0);
    }
    console.error(
      `Port ${config.port} is already in use by another program. Pass --port <number> to use another port.`
    );
    process.exit(1);
  }
  console.error(`Sauma Bridge failed to start: ${err.message}`);
  process.exit(1);
});

server.listen(config.port, config.host, async () => {
  const actualPort = server.address()?.port || config.port;
  const lanAddresses = getLanAddresses();
  const tailscale = await refreshTailscaleStatus();
  const pairingHosts = buildPairingHosts(lanAddresses, tailscale);
  const pairingUri = pairingManager.buildPairingUri({
    host: pairingHosts.primary,
    port: actualPort,
    alternates: pairingHosts.alternates,
  });

  console.log("=========================================================");
  console.log(" Sauma Bridge v1.2.2 (Universal ACP + Local Sync Daemon)");
  console.log("=========================================================");
  console.log(` Machine:     ${config.machineName}`);
  console.log(` Listening:   http://${config.host}:${actualPort}`);
  console.log(` Sync DB:     ${syncDb.engine} (${config.syncDbPath})`);
  console.log(` Fingerprint: ${config.serverFingerprint}`);
  const urlLines = lanAddresses.map((addr) => {
    const tag = addr.isTailscale ? " [Tailscale]" : addr.isVirtual ? " [Virtual]" : " [LAN]";
    return `   - http://${addr.address}:${actualPort}${tag} (${addr.interface})`;
  });
  if (tailscale && (tailscale.dnsName || tailscale.ipv4)) {
    if (tailscale.dnsName) urlLines.push(`   - http://${tailscale.dnsName}:${actualPort} [Tailscale MagicDNS] (tailscale CLI)`);
    if (tailscale.ipv4 && !lanAddresses.some((a) => a.address === tailscale.ipv4)) {
      urlLines.push(`   - http://${tailscale.ipv4}:${actualPort} [Tailscale] (tailscale CLI)`);
    }
  }
  if (urlLines.length > 0) {
    console.log(" Reachable URLs:");
    for (const line of urlLines) console.log(line);
  } else {
    console.log(" Reachable URLs: none found (is Tailscale or Wi-Fi connected?)");
  }
  console.log(` Pairing URI: ${pairingUri}`);
  console.log(` Config:      ${config.configPath}`);

  try {
    const { agents } = await detectAgents({ lsClient });
    const ready = agents.filter((a) => a.installed).map((a) => a.name);
    console.log(
      ` Agents:      ${ready.length > 0 ? ready.join(", ") : "None detected yet (npx ACP available)"}`
    );
  } catch (err) {
    console.warn(` Agents:      detection skipped (${err.message})`);
  }

  if (showQr) {
    console.log("\n Scan this QR code in the Sauma iPhone app:\n");
    try {
      console.log(renderQrTerminal(pairingUri));
    } catch (err) {
      console.warn(` (QR render skipped: ${err.message})`);
    }
    console.log("");
  }
  if (qrRequested) {
    console.log(" Keep this terminal open while scanning the QR code on your iPhone.");
  }
  console.log("=========================================================");
});

function shutdown() {
  acpManager.shutdown();
  claudeStore.shutdown();
  syncDb.close();
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(0), 2000).unref();
}

process.on("SIGINT", shutdown);
process.on("SIGTERM", shutdown);
