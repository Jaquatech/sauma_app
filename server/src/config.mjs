import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
export const REPO_ROOT = path.resolve(__dirname, "..", "..");
export const DEFAULT_DATA_DIR = path.join(REPO_ROOT, "data");

export function loadConfig(overrides = {}) {
  const dataDir =
    overrides.dataDir ||
    process.env.SAUMA_DATA_DIR ||
    process.env.AG_BRIDGE_DATA_DIR ||
    DEFAULT_DATA_DIR;
  const attachmentsDir = path.join(dataDir, "attachments");
  const configPath = path.join(dataDir, "bridge-config.json");

  fs.mkdirSync(attachmentsDir, { recursive: true });

  let persisted = {};
  if (fs.existsSync(configPath)) {
    try {
      persisted = JSON.parse(fs.readFileSync(configPath, "utf8"));
    } catch {
      persisted = {};
    }
  }

  let changed = false;
  let authToken =
    overrides.authToken ||
    process.env.SAUMA_TOKEN ||
    process.env.AG_BRIDGE_TOKEN ||
    persisted.authToken ||
    "";
  if (!authToken) {
    authToken = crypto.randomBytes(24).toString("hex");
    persisted.authToken = authToken;
    changed = true;
  }

  let serverFingerprint =
    overrides.serverFingerprint ||
    process.env.SAUMA_FINGERPRINT ||
    persisted.serverFingerprint ||
    "";
  if (!serverFingerprint) {
    serverFingerprint = crypto
      .createHash("sha256")
      .update(crypto.randomBytes(16))
      .digest("hex")
      .slice(0, 16);
    persisted.serverFingerprint = serverFingerprint;
    changed = true;
  }

  const host =
    overrides.host ||
    process.env.SAUMA_HOST ||
    process.env.AG_BRIDGE_HOST ||
    persisted.host ||
    "0.0.0.0";
  const port = Number(
    overrides.port !== undefined
      ? overrides.port
      : process.env.SAUMA_PORT || process.env.AG_BRIDGE_PORT || persisted.port || 8787
  );
  const machineName =
    overrides.machineName ||
    process.env.SAUMA_MACHINE_NAME ||
    process.env.AG_MACHINE_NAME ||
    persisted.machineName ||
    os.hostname();

  const shouldPersist =
    changed &&
    !overrides.authToken &&
    !process.env.SAUMA_TOKEN &&
    !process.env.AG_BRIDGE_TOKEN;
  if (shouldPersist || (changed && !overrides.dataDir)) {
    const toSave = {
      host: persisted.host || "0.0.0.0",
      port: persisted.port || 8787,
      authToken: persisted.authToken || authToken,
      serverFingerprint,
      machineName: persisted.machineName || os.hostname(),
    };
    fs.writeFileSync(configPath, JSON.stringify(toSave, null, 2) + "\n", "utf8");
  }

  return {
    host,
    port,
    authToken,
    serverFingerprint,
    machineName,
    dataDir,
    attachmentsDir,
    configPath,
    syncDbPath: path.join(dataDir, "sauma-sync.sqlite"),
  };
}

const VIRTUAL_IFACE_RE =
  /vEthernet|WSL|Hyper-V|VMware|VirtualBox|Docker|Loopback|utun|awdl|llw|bridge/i;

export function getLanAddresses() {
  const ifaces = os.networkInterfaces();
  const addresses = [];
  for (const [name, list] of Object.entries(ifaces)) {
    if (!list) continue;
    for (const info of list) {
      if (info.family !== "IPv4" || info.internal) continue;
      const isTailscale =
        /^100\.(6[4-9]|[7-9]\d|1[0-1]\d|12[0-7])\./.test(info.address) ||
        /tailscale/i.test(name);
      const isLinkLocal = /^169\.254\./.test(info.address);
      const isVirtual = !isTailscale && (VIRTUAL_IFACE_RE.test(name) || isLinkLocal);
      const isPhysical = !isTailscale && !isVirtual;

      let priority = 2; // virtual / fallback
      if (isTailscale) priority = 0;
      else if (isPhysical) priority = 1;

      addresses.push({
        interface: name,
        address: info.address,
        isTailscale,
        isVirtual,
        priority,
      });
    }
  }
  addresses.sort((a, b) => {
    if (a.priority !== b.priority) return a.priority - b.priority;
    return a.interface.localeCompare(b.interface);
  });
  return addresses.map(({ priority: _p, ...rest }) => rest);
}
