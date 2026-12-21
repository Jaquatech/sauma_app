import os from "node:os";

export function redactSensitive(text) {
  return String(text ?? "")
    .replace(/Bearer\s+[A-Za-z0-9._~+/=-]+/gi, "Bearer [REDACTED]")
    .replace(/([?&]token=)[^&\s"']+/gi, "$1[REDACTED]")
    .replace(/("authToken"\s*:\s*")[^"]+(")/gi, "$1[REDACTED]$2")
    .replace(/("csrfToken"\s*:\s*")[^"]+(")/gi, "$1[REDACTED]$2")
    .replace(/(x-antigravity-csrf-token["']?\s*[:=]\s*["']?)[^\s"',}]+/gi, "$1[REDACTED]");
}

export class LogRingBuffer {
  constructor(capacity = 300) {
    this.capacity = capacity;
    this.entries = [];
    this.nextId = 1;
  }

  push(level, message) {
    const entry = {
      id: String(this.nextId++),
      timestamp: new Date().toISOString(),
      level: String(level || "INFO").toUpperCase(),
      message: redactSensitive(message),
    };
    this.entries.push(entry);
    if (this.entries.length > this.capacity) {
      this.entries.splice(0, this.entries.length - this.capacity);
    }
    return entry;
  }

  list() {
    return [...this.entries];
  }
}

export class CommandHistory {
  constructor(capacity = 100) {
    this.capacity = capacity;
    this.entries = [];
  }

  record(entry) {
    this.entries.unshift({
      ...entry,
      command: redactSensitive(entry.command),
      stdout: redactSensitive(entry.stdout),
      stderr: redactSensitive(entry.stderr),
    });
    if (this.entries.length > this.capacity) {
      this.entries.length = this.capacity;
    }
  }

  list() {
    return [...this.entries];
  }
}

export function getSystemTelemetry({ config, lsInfo, projectCount, startedAt }) {
  const cpus = os.cpus() || [];
  return {
    machineName: config.machineName,
    hostname: os.hostname(),
    platform: process.platform,
    arch: process.arch,
    osRelease: os.release(),
    cpuModel: cpus[0]?.model?.trim() || "Unknown CPU",
    cpuCores: cpus.length || 1,
    totalMemBytes: os.totalmem(),
    freeMemBytes: os.freemem(),
    systemUptimeSeconds: Math.floor(os.uptime()),
    bridgeUptimeSeconds: Math.floor((Date.now() - startedAt) / 1000),
    nodeVersion: process.version,
    lsConnected: Boolean(lsInfo),
    lsAddress: lsInfo?.address || null,
    lsVersion: lsInfo?.lsVersion || null,
    lsPid: lsInfo?.pid || null,
    projectCount: Number(projectCount) || 0,
  };
}
