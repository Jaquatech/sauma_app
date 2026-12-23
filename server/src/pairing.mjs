import crypto from "node:crypto";

const CODE_ALPHABET = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"; // Unambiguous uppercase (no 0/O/1/I)
const DEFAULT_TTL_MS = 15 * 60 * 1000;
const MAX_FAILED_ATTEMPTS = 5;

function generateCode(length = 8) {
  const bytes = crypto.randomBytes(length);
  let out = "";
  for (let i = 0; i < length; i++) {
    out += CODE_ALPHABET[bytes[i] % CODE_ALPHABET.length];
  }
  return out;
}

function timingSafeEqualStr(expected, candidate) {
  if (!expected || !candidate) return false;
  const a = Buffer.from(String(expected));
  const b = Buffer.from(String(candidate));
  if (a.length !== b.length) return false;
  return crypto.timingSafeEqual(a, b);
}

export class PairingManager {
  constructor(config, options = {}) {
    this.config = config;
    this.ttlMs = Number(options.ttlMs) || DEFAULT_TTL_MS;
    this.maxFailedAttempts = Number(options.maxFailedAttempts) || MAX_FAILED_ATTEMPTS;
    this.code = "";
    this.expiresAt = 0;
    this.failedAttempts = 0;
    this.refreshCode();
  }

  refreshCode() {
    this.code = generateCode(8);
    this.expiresAt = Date.now() + this.ttlMs;
    this.failedAttempts = 0;
    return {
      code: this.code,
      expiresAt: new Date(this.expiresAt).toISOString(),
    };
  }

  getActiveCode() {
    if (!this.code || Date.now() >= this.expiresAt) {
      this.refreshCode();
    }
    return {
      code: this.code,
      expiresAt: new Date(this.expiresAt).toISOString(),
    };
  }

  buildPairingUri({ host, port, alternates = [] }) {
    const { code } = this.getActiveCode();
    const params = new URLSearchParams({
      v: "1",
      host: String(host),
      port: String(port),
      code,
      fp: String(this.config.serverFingerprint || ""),
      name: String(this.config.machineName || "Sauma Host"),
    });
    // Fallback hosts (e.g. Tailscale MagicDNS name, Tailscale IP), comma-separated.
    const alt = alternates.filter(Boolean).map(String);
    if (alt.length > 0) params.set("alt", alt.join(","));
    return `sauma://pair?${params.toString()}`;
  }

  buildDirectPairingUri({ url }) {
    const params = new URLSearchParams({
      url: String(url),
      token: String(this.config.authToken || ""),
      name: String(this.config.machineName || "Sauma Host"),
    });
    if (this.config.serverFingerprint) {
      params.set("fp", String(this.config.serverFingerprint));
    }
    return `sauma://pair?${params.toString()}`;
  }

  exchange({ code, expectedFp, deviceName } = {}) {
    const active = this.getActiveCode();
    const normalizedCandidate = String(code || "")
      .trim()
      .toUpperCase()
      .replace(/[\s-]/g, "");

    if (expectedFp && !timingSafeEqualStr(this.config.serverFingerprint, String(expectedFp).trim())) {
      this._recordFailure();
      const err = new Error("Server fingerprint mismatch. Please re-scan the current QR code.");
      err.statusCode = 403;
      throw err;
    }

    if (!timingSafeEqualStr(active.code, normalizedCandidate)) {
      const rotated = this._recordFailure();
      const msg = rotated
        ? "Too many invalid pairing attempts. Pairing code was rotated."
        : "Invalid or expired pairing code.";
      const err = new Error(msg);
      err.statusCode = 401;
      throw err;
    }

    this.failedAttempts = 0;
    return {
      ok: true,
      machineName: this.config.machineName,
      authToken: this.config.authToken,
      serverFingerprint: this.config.serverFingerprint,
      port: this.config.port,
      deviceName: deviceName ? String(deviceName).slice(0, 80) : null,
    };
  }

  _recordFailure() {
    this.failedAttempts += 1;
    if (this.failedAttempts >= this.maxFailedAttempts) {
      this.refreshCode();
      return true;
    }
    return false;
  }
}
