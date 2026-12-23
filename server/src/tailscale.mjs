import { execFile } from "node:child_process";
import path from "node:path";

// Where the Tailscale CLI usually lives. The bare name works when it is on PATH.
const CLI_CANDIDATES =
  process.platform === "win32"
    ? [
        "tailscale",
        path.join(process.env.ProgramFiles || "C:\\Program Files", "Tailscale", "tailscale.exe"),
      ]
    : [
        "tailscale",
        "/usr/bin/tailscale",
        "/usr/local/bin/tailscale",
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
      ];

let cached = null;

/** Pulls the IPv4 Tailscale address and MagicDNS name out of `tailscale status --json`. */
export function parseTailscaleStatus(json) {
  const self = json && json.Self;
  if (!self) return null;
  const ipv4 = (self.TailscaleIPs || []).find((ip) => /^100\.(6[4-9]|[7-9]\d|1[0-1]\d|12[0-7])\./.test(ip)) || null;
  const dnsName = String(self.DNSName || "").replace(/\.$/, "") || null;
  if (!ipv4 && !dnsName) return null;
  return { ipv4, dnsName, online: self.Online !== false };
}

/** Runs the Tailscale CLI (best effort). Resolves null when Tailscale is missing or not running. */
export function queryTailscaleStatus({ timeoutMs = 4000 } = {}) {
  return new Promise((resolve) => {
    let i = 0;
    const next = () => {
      if (i >= CLI_CANDIDATES.length) return resolve(null);
      const bin = CLI_CANDIDATES[i++];
      execFile(bin, ["status", "--json"], { timeout: timeoutMs, windowsHide: true, maxBuffer: 8 * 1024 * 1024 }, (err, stdout) => {
        if (err) return next();
        try {
          resolve(parseTailscaleStatus(JSON.parse(String(stdout).replace(/^\uFEFF/, ""))));
        } catch {
          next();
        }
      });
    };
    next();
  });
}

/** Refreshes the cached Tailscale info. Call once at startup. */
export async function refreshTailscaleStatus(options) {
  cached = await queryTailscaleStatus(options);
  return cached;
}

export function getCachedTailscaleStatus() {
  return cached;
}

/**
 * Picks the host the QR code points at (first non-Tailscale address, so home Wi-Fi stays fast)
 * and the alternates the phone can fall back to: the MagicDNS name, then the Tailscale IP.
 */
export function buildPairingHosts(lanAddresses, tailscale = cached) {
  const physical = lanAddresses.find((a) => !a.isTailscale);
  const tsAddrs = lanAddresses.filter((a) => a.isTailscale).map((a) => a.address);
  const alternates = [];
  if (tailscale?.dnsName) alternates.push(tailscale.dnsName);
  if (tailscale?.ipv4) alternates.push(tailscale.ipv4);
  for (const ip of tsAddrs) if (!alternates.includes(ip)) alternates.push(ip);
  const primary = physical?.address || alternates[0] || "127.0.0.1";
  return { primary, alternates: alternates.filter((h) => h !== primary) };
}
