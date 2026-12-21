import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
export const REPO_ROOT = path.resolve(__dirname, "..", "..");
export const DEFAULT_DATA_DIR = path.join(REPO_ROOT, "data");

export function loadConfig(overrides = {}) {
  const dataDir = overrides.dataDir || process.env.AG_BRIDGE_DATA_DIR || DEFAULT_DATA_DIR;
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
    overrides.authToken || process.env.AG_BRIDGE_TOKEN || persisted.authToken || "";
  if (!authToken) {
    authToken = crypto.randomBytes(24).toString("hex");
    persisted.authToken = authToken;
    changed = true;
  }

  const host =
    overrides.host || process.env.AG_BRIDGE_HOST || persisted.host || "0.0.0.0";
  const port = Number(
    overrides.port !== undefined
      ? overrides.port
      : process.env.AG_BRIDGE_PORT || persisted.port || 8787
  );
  const machineName =
    overrides.machineName ||
    process.env.AG_MACHINE_NAME ||
    persisted.machineName ||
    os.hostname();
  const githubRepo =
    overrides.githubRepo !== undefined
      ? overrides.githubRepo
      : process.env.AG_GITHUB_REPO || persisted.githubRepo || "Jaquatech/antigravity-iphone";

  if (changed && !overrides.authToken && !process.env.AG_BRIDGE_TOKEN) {
    const toSave = {
      host: persisted.host || "0.0.0.0",
      port: persisted.port || 8787,
      authToken,
      machineName: persisted.machineName || os.hostname(),
      githubRepo: persisted.githubRepo || "Jaquatech/antigravity-iphone",
    };
    fs.writeFileSync(configPath, JSON.stringify(toSave, null, 2) + "\n", "utf8");
  }

  return {
    host,
    port,
    authToken,
    machineName,
    githubRepo,
    dataDir,
    attachmentsDir,
    configPath,
  };
}

export function getLanAddresses() {
  const ifaces = os.networkInterfaces();
  const addresses = [];
  for (const [name, list] of Object.entries(ifaces)) {
    if (!list) continue;
    for (const info of list) {
      if (info.family === "IPv4" && !info.internal) {
        const isTailscale =
          /^100\.(6[4-9]|[7-9]\d|1[0-1]\d|12[0-7])\./.test(info.address) ||
          /tailscale/i.test(name);
        addresses.push({
          interface: name,
          address: info.address,
          isTailscale,
        });
      }
    }
  }
  addresses.sort((a, b) => Number(b.isTailscale) - Number(a.isTailscale));
  return addresses;
}
