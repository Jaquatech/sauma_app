import { loadConfig, getLanAddresses } from "./config.mjs";
import { AntigravityLSClient } from "./lsClient.mjs";
import { AttachmentStore } from "./attachments.mjs";
import { LogRingBuffer, CommandHistory } from "./diagnostics.mjs";
import { createBridgeServer } from "./httpServer.mjs";

const config = loadConfig();
const lsClient = new AntigravityLSClient();
const attachmentStore = new AttachmentStore(config.attachmentsDir);
const logBuffer = new LogRingBuffer();
const commandHistory = new CommandHistory();
const server = createBridgeServer({ config, lsClient, attachmentStore, logBuffer, commandHistory });

server.listen(config.port, config.host, async () => {
  const lanAddresses = getLanAddresses();
  const primaryIp = lanAddresses[0]?.address || "127.0.0.1";
  const primaryUrl = `http://${primaryIp}:${config.port}`;

  console.log("=========================================================");
  console.log(" Antigravity iPhone Companion Bridge");
  console.log("=========================================================");
  console.log(` Machine:    ${config.machineName}`);
  console.log(` Listening:  http://${config.host}:${config.port}`);
  if (lanAddresses.length > 0) {
    console.log(" Reachable URLs:");
    for (const addr of lanAddresses) {
      const tag = addr.isTailscale ? " [Tailscale]" : " [LAN]";
      console.log(`   - http://${addr.address}:${config.port}${tag} (${addr.interface})`);
    }
  }
  console.log(` Auth Token: ${config.authToken}`);
  console.log(
    ` Pairing:    antigravity://pair?url=${encodeURIComponent(primaryUrl)}&token=${encodeURIComponent(
      config.authToken
    )}&name=${encodeURIComponent(config.machineName)}`
  );
  console.log(` Config:     ${config.configPath}`);

  try {
    const conn = await lsClient.discover();
    const projects = lsClient.listProjects();
    console.log(
      ` Antigravity LS: connected (${conn.address}, v${conn.lsVersion}, ${projects.length} projects)`
    );
  } catch (err) {
    console.warn(` Antigravity LS: not yet connected (${err.message})`);
  }
  console.log("=========================================================");
});

function shutdown() {
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(0), 2000).unref();
}

process.on("SIGINT", shutdown);
process.on("SIGTERM", shutdown);
