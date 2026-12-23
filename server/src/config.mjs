import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
export const REPO_ROOT = path.resolve(__dirname, "..", "..");
// Legacy location: inside the package itself. With `npx`, that is the npx cache, which gets wiped.
export const LEGACY_DATA_DIR = path.join(REPO_ROOT, "data");

/** Stable per-user data folder that survives npx cache cleanups and package upgrades. */
export function defaultDataDir() {
  if (process.platform === "win32") {
    const base = process.env.LOCALAPPDATA || path.join(os.homedir(), "AppData", "Local");
    return path.join(base, "Sauma Bridge");
  }
  if (process.platform === "darwin") {
    return path.join(os.homedir(), "Library", "Application Support", "Sauma Bridge");
  }
  const xdg = process.env.XDG_DATA_HOME || path.join(os.homedir(), ".local", "share");
  return path.join(xdg, "sauma-bridge");
}

export const DEFAULT_DATA_DIR = defaultDataDir();

/**
 * Copies bridge data from the legacy package folder into the stable folder, once.
 * Existing files in the target are never overwritten. Returns the list of copied entries.
 */
export function migrateLegacyDataDir(legacyDir, targetDir) {
  const copied = [];
  if (path.resolve(legacyDir) === path.resolve(targetDir)) return copied;
  if (!fs.existsSync(path.join(legacyDir, "bridge-config.json"))) return copied;
  if (fs.existsSync(path.join(targetDir, "bridge-config.json"))) return copied;
  fs.mkdirSync(targetDir, { recursive: true });
  for (const entry of fs.readdirSync(legacyDir)) {
    const from = path.join(legacyDir, entry);
    const to = path.join(targetDir, entry);
    if (fs.existsSync(to)) continue;
    fs.cpSync(from, to, { recursive: true, errorOnExist: false, force: false });
    copied.push(entry);
  }
  return copied;
}

export function loadConfig(overrides = {}) {
  const usingDefault = !(overrides.dataDir || process.env.SAUMA_DATA_DIR || process.env.AG_BRIDGE_DATA_DIR);
  const dataDir =
    overrides.dataDir ||
    process.env.SAUMA_DATA_DIR ||
    process.env.AG_BRIDGE_DATA_DIR ||
    DEFAULT_DATA_DIR;
  if (usingDefault) {
    const copied = migrateLegacyDataDir(LEGACY_DATA_DIR, dataDir);
    if (copied.length > 0) {
      console.log(` Migrated bridge data from ${LEGACY_DATA_DIR} to ${dataDir}`);
    }
  }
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

export function isTailscaleIPv4(address) {
  return /^100\.(6[4-9]|[7-9]\d|1[0-1]\d|12[0-7])\./.test(String(address || ""));
}

export function getLanAddresses() {
  const ifaces = os.networkInterfaces();
  const addresses = [];
  for (const [name, list] of Object.entries(ifaces)) {
    if (!list) continue;
    for (const info of list) {
      if (info.family !== "IPv4" || info.internal) continue;
      // Tailscale uses 100.64.0.0/10. A Tailscale adapter with only a 169.254.x (link-local)
      // address is not connected, so it must never be used as a Tailscale address.
      const isLinkLocal = /^169\.254\./.test(info.address);
      const isTailscale = isTailscaleIPv4(info.address);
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
