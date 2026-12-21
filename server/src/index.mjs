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

const args = process.argv.slice(2);
if (args.includes("--help") || args.includes("-h")) {
  console.log(`Sauma Bridge v1.2.0 — Universal ACP & Local Companion Bridge for Sauma iOS

Usage:
  sauma-bridge [options]

Options:
  --port <number>   Override listen port (default: 8787)
  --host <addr>     Override bind host (default: 0.0.0.0)
  --no-qr           Do not print terminal QR code on startup
  --print-qr        Print pairing URI and QR code then continue running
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

const config = loadConfig(overrides);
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

server.listen(config.port, config.host, async () => {
  const actualPort = server.address()?.port || config.port;
  const lanAddresses = getLanAddresses();
  const primaryIp = lanAddresses[0]?.address || "127.0.0.1";
  const pairingUri = pairingManager.buildPairingUri({ host: primaryIp, port: actualPort });

  console.log("=========================================================");
  console.log(" Sauma Bridge v1.2.0 (Universal ACP + Local Sync Daemon)");
  console.log("=========================================================");
  console.log(` Machine:     ${config.machineName}`);
  console.log(` Listening:   http://${config.host}:${actualPort}`);
  console.log(` Sync DB:     ${syncDb.engine} (${config.syncDbPath})`);
  console.log(` Fingerprint: ${config.serverFingerprint}`);
  if (lanAddresses.length > 0) {
    console.log(" Reachable URLs:");
    for (const addr of lanAddresses) {
      const tag = addr.isTailscale ? " [Tailscale]" : addr.isVirtual ? " [Virtual]" : " [LAN]";
      console.log(`   - http://${addr.address}:${actualPort}${tag} (${addr.interface})`);
    }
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
