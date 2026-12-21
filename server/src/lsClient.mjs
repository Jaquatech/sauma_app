import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";

function isPidAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (err) {
    return err && err.code === "EPERM";
  }
}

function decodeFolderUri(uri) {
  if (!uri || typeof uri !== "string") return "";
  try {
    if (uri.startsWith("file://")) {
      return fileURLToPath(uri);
    }
  } catch {
    // Fall through to manual decode
  }
  return decodeURIComponent(uri.replace(/^file:\/\/\/?/, ""));
}

function getDefaultGeminiDir() {
  return path.join(os.homedir(), ".gemini");
}

function runExecFile(exePath, args, options) {
  return new Promise((resolve, reject) => {
    execFile(exePath, args, options, (err, stdout, stderr) => {
      if (err) {
        const detail = (stderr || stdout || err.message || "").toString().trim();
        const wrapped = new Error(`agentapi failed: ${detail}`);
        wrapped.cause = err;
        reject(wrapped);
        return;
      }
      resolve({ stdout: stdout?.toString() || "", stderr: stderr?.toString() || "" });
    });
  });
}

export class AntigravityLSClient {
  constructor(options = {}) {
    this.geminiDir = options.geminiDir || process.env.ANTIGRAVITY_GEMINI_DIR || getDefaultGeminiDir();
    this.antigravityDir = path.join(this.geminiDir, "antigravity");
    this.daemonDir = path.join(this.antigravityDir, "daemon");
    this.projectsDir = path.join(this.geminiDir, "config", "projects");
    this.agentApiExeOverride = options.agentApiExe || null;
    this.cached = null;
    this.pinnedPort = null;
  }

  async _probeEndpoint(address, csrfToken, timeoutMs = 2000) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
      const res = await fetch(
        `http://${address}/product.v1.ConversationService/ListConversations`,
        {
          method: "POST",
          headers: {
            "Content-Type": "application/json",
            "Connect-Protocol-Version": "1",
            "x-antigravity-csrf-token": csrfToken,
          },
          body: JSON.stringify({ pageSize: 1 }),
          signal: controller.signal,
        }
      );
      if (!res.ok) return false;
      const text = await res.text();
      JSON.parse(text || "{}");
      return true;
    } catch {
      return false;
    } finally {
      clearTimeout(timer);
    }
  }

  _readHubEntries() {
    if (!fs.existsSync(this.daemonDir)) return [];
    return fs
      .readdirSync(this.daemonDir)
      .filter((name) => /^hub_\d+\.json$/i.test(name))
      .map((name) => {
        const fullPath = path.join(this.daemonDir, name);
        const stat = fs.statSync(fullPath);
        return { name, fullPath, mtimeMs: stat.mtimeMs };
      })
      .sort((a, b) => b.mtimeMs - a.mtimeMs);
  }

  async listInstances() {
    const activeAddr = this.cached?.address || null;
    const seen = new Set();
    const instances = [];

    const envAddr = process.env.ANTIGRAVITY_LS_ADDRESS;
    const envToken = process.env.ANTIGRAVITY_CSRF_TOKEN;
    if (envAddr && envToken) {
      const ok = await this._probeEndpoint(envAddr, envToken, 800);
      if (ok) {
        const portMatch = String(envAddr).match(/:(\d+)$/);
        const httpPort = portMatch ? Number(portMatch[1]) : null;
        seen.add(envAddr);
        instances.push({
          id: httpPort ? `port-${httpPort}` : "env-active",
          address: envAddr,
          httpPort,
          lsVersion: process.env.ANTIGRAVITY_LS_VERSION || "unknown",
          pid: null,
          source: "env",
          isActive: activeAddr ? activeAddr === envAddr : true,
        });
      }
    }

    for (const entry of this._readHubEntries()) {
      let hub;
      try {
        hub = JSON.parse(fs.readFileSync(entry.fullPath, "utf8"));
      } catch {
        continue;
      }
      if (!hub || !hub.httpPort || !hub.csrfToken) continue;
      if (hub.pid && !isPidAlive(Number(hub.pid))) continue;

      const candidateAddr = `localhost:${hub.httpPort}`;
      if (seen.has(candidateAddr)) continue;
      const ok = await this._probeEndpoint(candidateAddr, hub.csrfToken, 800);
      if (!ok) continue;

      seen.add(candidateAddr);
      instances.push({
        id: `port-${hub.httpPort}`,
        address: candidateAddr,
        httpPort: Number(hub.httpPort),
        lsVersion: hub.lsVersion || "unknown",
        pid: Number(hub.pid) || null,
        source: entry.name,
        isActive: activeAddr === candidateAddr,
      });
    }

    if (instances.length > 0 && !instances.some((i) => i.isActive)) {
      instances[0].isActive = true;
    }
    return instances;
  }

  async selectInstance({ httpPort, address } = {}) {
    const targetAddr = address
      ? String(address)
      : httpPort
      ? `localhost:${Number(httpPort)}`
      : null;
    if (!targetAddr) {
      throw new Error("httpPort or address is required to select an instance");
    }

    for (const entry of this._readHubEntries()) {
      let hub;
      try {
        hub = JSON.parse(fs.readFileSync(entry.fullPath, "utf8"));
      } catch {
        continue;
      }
      if (!hub || !hub.httpPort || !hub.csrfToken) continue;
      const candidateAddr = `localhost:${hub.httpPort}`;
      if (candidateAddr === targetAddr || Number(hub.httpPort) === Number(httpPort)) {
        const ok = await this._probeEndpoint(candidateAddr, hub.csrfToken, 1200);
        if (!ok) {
          throw new Error(`Instance ${candidateAddr} is not responding`);
        }
        this.pinnedPort = Number(hub.httpPort);
        this.cached = {
          address: candidateAddr,
          csrfToken: hub.csrfToken,
          lsVersion: hub.lsVersion || "unknown",
          pid: Number(hub.pid) || null,
          source: entry.name,
        };
        return {
          id: `port-${hub.httpPort}`,
          address: candidateAddr,
          httpPort: Number(hub.httpPort),
          lsVersion: hub.lsVersion || "unknown",
          pid: Number(hub.pid) || null,
          source: entry.name,
          isActive: true,
        };
      }
    }

    throw new Error(`Active Antigravity instance not found: ${targetAddr}`);
  }

  async discover({ force = false } = {}) {
    if (this.cached && !force) {
      return this.cached;
    }

    const entries = this._readHubEntries();

    // 0. If user explicitly pinned an LS instance, prefer it if still alive
    if (this.pinnedPort) {
      for (const entry of entries) {
        let hub;
        try {
          hub = JSON.parse(fs.readFileSync(entry.fullPath, "utf8"));
        } catch {
          continue;
        }
        if (Number(hub?.httpPort) !== this.pinnedPort || !hub?.csrfToken) continue;
        if (hub.pid && !isPidAlive(Number(hub.pid))) continue;
        const candidateAddr = `localhost:${hub.httpPort}`;
        const ok = await this._probeEndpoint(candidateAddr, hub.csrfToken, 1200);
        if (ok) {
          this.cached = {
            address: candidateAddr,
            csrfToken: hub.csrfToken,
            lsVersion: hub.lsVersion || "unknown",
            pid: Number(hub.pid) || null,
            source: entry.name,
          };
          return this.cached;
        }
      }
    }

    // 1. Check injected environment variables first (e.g. when running inside Antigravity)
    const envAddr = process.env.ANTIGRAVITY_LS_ADDRESS;
    const envToken = process.env.ANTIGRAVITY_CSRF_TOKEN;
    if (envAddr && envToken) {
      const ok = await this._probeEndpoint(envAddr, envToken, 2000);
      if (ok) {
        this.cached = {
          address: envAddr,
          csrfToken: envToken,
          lsVersion: process.env.ANTIGRAVITY_LS_VERSION || "unknown",
          pid: null,
          source: "env",
        };
        return this.cached;
      }
    }

    // 2. Scan ~/.gemini/antigravity/daemon/hub_*.json sorted by mtime desc
    if (!fs.existsSync(this.daemonDir)) {
      this.cached = null;
      throw new Error(`Antigravity daemon directory not found: ${this.daemonDir}`);
    }

    for (const entry of entries) {
      let hub;
      try {
        hub = JSON.parse(fs.readFileSync(entry.fullPath, "utf8"));
      } catch {
        continue;
      }
      if (!hub || !hub.httpPort || !hub.csrfToken) continue;
      if (hub.pid && !isPidAlive(Number(hub.pid))) continue;

      const candidateAddr = `localhost:${hub.httpPort}`;
      const ok = await this._probeEndpoint(candidateAddr, hub.csrfToken, 800);
      if (ok) {
        this.cached = {
          address: candidateAddr,
          csrfToken: hub.csrfToken,
          lsVersion: hub.lsVersion || "unknown",
          pid: Number(hub.pid) || null,
          source: entry.name,
        };
        return this.cached;
      }
    }

    this.cached = null;
    throw new Error(
      "Could not connect to a running Antigravity language server. Make sure the Antigravity Desktop App is open."
    );
  }

  async rpc(method, body = {}) {
    let conn = await this.discover();
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        const res = await fetch(
          `http://${conn.address}/product.v1.ConversationService/${method}`,
          {
            method: "POST",
            headers: {
              "Content-Type": "application/json",
              "Connect-Protocol-Version": "1",
              "x-antigravity-csrf-token": conn.csrfToken,
            },
            body: JSON.stringify(body),
          }
        );
        const text = await res.text();
        if (!res.ok) {
          throw new Error(`ConversationService.${method} HTTP ${res.status}: ${text}`);
        }
        return JSON.parse(text || "{}");
      } catch (err) {
        const isNetErr =
          err?.cause?.code === "ECONNREFUSED" ||
          /fetch failed|ECONNREFUSED|ECONNRESET/i.test(err?.message || "");
        if (attempt === 0 && isNetErr) {
          this.cached = null;
          conn = await this.discover({ force: true });
          continue;
        }
        throw err;
      }
    }
    throw new Error(`ConversationService.${method} failed after retry`);
  }

  async listConversations({
    pageSize = 50,
    pageToken,
    projectId,
    includeArchived = false,
  } = {}) {
    const body = {
      pageSize: Math.min(Math.max(Number(pageSize) || 50, 1), 100),
      includeArchived: Boolean(includeArchived),
    };
    if (pageToken) body.pageToken = String(pageToken);
    if (projectId) body.projectId = String(projectId);
    const data = await this.rpc("ListConversations", body);
    return {
      conversations: Array.isArray(data.conversations) ? data.conversations : [],
      nextPageToken: data.nextPageToken || null,
    };
  }

  async getConversation(conversationId) {
    const data = await this.rpc("GetConversation", { conversationId });
    return data.conversation || data;
  }

  async createConversation({ projectId, title, model, promptText } = {}) {
    const body = {};
    if (projectId) body.projectId = String(projectId);
    if (title) body.title = String(title);
    if (model && model !== "default") body.model = String(model);
    if (promptText && String(promptText).trim()) {
      body.prompt = [{ text: String(promptText) }];
    }
    const data = await this.rpc("CreateConversation", body);
    return data.conversation || data;
  }

  async updateConversation(conversationId, annotations = {}) {
    const data = await this.rpc("UpdateConversation", {
      conversationId,
      annotations,
    });
    return data.conversation || data;
  }

  async deleteConversation(conversationId) {
    await this.rpc("DeleteConversation", { conversationId });
    return { ok: true };
  }

  resolveAgentApiExe() {
    if (this.agentApiExeOverride && fs.existsSync(this.agentApiExeOverride)) {
      return this.agentApiExeOverride;
    }
    if (
      process.env.ANTIGRAVITY_AGENTAPI_EXE &&
      fs.existsSync(process.env.ANTIGRAVITY_AGENTAPI_EXE)
    ) {
      return process.env.ANTIGRAVITY_AGENTAPI_EXE;
    }
    if (process.env.LOCALAPPDATA) {
      const stdPath = path.join(
        process.env.LOCALAPPDATA,
        "Programs",
        "antigravity",
        "resources",
        "bin",
        "language_server.exe"
      );
      if (fs.existsSync(stdPath)) {
        return stdPath;
      }
    }
    const batPath = path.join(this.antigravityDir, "bin", "agentapi.bat");
    if (fs.existsSync(batPath)) {
      const content = fs.readFileSync(batPath, "utf8");
      const m = content.match(/"([^"]+language_server\.exe)"/i);
      if (m && fs.existsSync(m[1])) {
        return m[1];
      }
    }
    throw new Error("Could not locate Antigravity language_server.exe for agentapi.");
  }

  async sendMessage({ conversationId, promptText, model, title } = {}) {
    const conn = await this.discover();
    const exePath = this.resolveAgentApiExe();
    const isSidecar = Boolean(process.env.ANTIGRAVITY_EXECUTABLE_DATA_DIR);
    const env = {
      ...process.env,
      ANTIGRAVITY_LS_ADDRESS:
        isSidecar && process.env.ANTIGRAVITY_LS_ADDRESS
          ? process.env.ANTIGRAVITY_LS_ADDRESS
          : conn.address,
      ANTIGRAVITY_CSRF_TOKEN:
        isSidecar && process.env.ANTIGRAVITY_CSRF_TOKEN
          ? process.env.ANTIGRAVITY_CSRF_TOKEN
          : conn.csrfToken,
    };

    if (isSidecar) {
      const asUserArgs = ["agentapi", "send-message", "--as-user"];
      if (model && model !== "default") {
        asUserArgs.push(`--model=${model}`);
      }
      if (title) {
        asUserArgs.push(`--title=${title}`);
      }
      asUserArgs.push(conversationId, String(promptText));
      try {
        await runExecFile(exePath, asUserArgs, {
          env,
          timeout: 30000,
          windowsHide: true,
        });
        return { ok: true, mode: "as-user" };
      } catch (err) {
        if (!/only be used by a sidecar/i.test(err?.message || "")) {
          throw err;
        }
      }
    }

    const wrappedPrompt = `User reply from Sauma iOS:\n[SAUMA_USER_MESSAGE_START]\n${String(
      promptText
    )}\n[SAUMA_USER_MESSAGE_END]`;
    const fallbackArgs = [
      "agentapi",
      "send-message",
      `--title=${title || "Sauma iOS"}`,
      conversationId,
      wrappedPrompt,
    ];
    await runExecFile(exePath, fallbackArgs, {
      env,
      timeout: 30000,
      windowsHide: true,
    });
    return { ok: true, mode: "agent-message" };
  }

  listProjects({ includeSidecars = false } = {}) {
    const projects = [];
    if (fs.existsSync(this.projectsDir)) {
      const files = fs
        .readdirSync(this.projectsDir)
        .filter((name) => name.endsWith(".json"));

      for (const file of files) {
        try {
          const raw = JSON.parse(
            fs.readFileSync(path.join(this.projectsDir, file), "utf8")
          );
          if (!raw || !raw.id) continue;
          const isSidecar = Boolean(raw.sidecar);
          if (isSidecar && !includeSidecars) continue;

          const resources = Array.isArray(raw.projectResources?.resources)
            ? raw.projectResources.resources
            : [];
          const folders = resources
            .map((r) => decodeFolderUri(r?.gitFolder?.folderUri || r?.folderUri))
            .filter(Boolean);

          projects.push({
            id: String(raw.id),
            name: String(raw.name || raw.id),
            folders,
            agentId: "antigravity-desktop",
            isSidecar,
            sidecarId: raw.sidecar?.sidecarId || null,
          });
        } catch {
          // Ignore malformed project files
        }
      }
    }

    if (projects.length === 0) {
      const rawWorkspaces = process.env.SAUMA_WORKSPACES || "";
      const candidates = rawWorkspaces
        .split(path.delimiter)
        .map((p) => p.trim())
        .filter((p) => p && fs.existsSync(p));
      const fallbackDirs = candidates.length > 0 ? candidates : [process.cwd()];
      fallbackDirs.forEach((dir, idx) => {
        projects.push({
          id: `workspace-${idx}`,
          name: path.basename(dir) || dir,
          folders: [dir],
          agentId: "antigravity-desktop",
          isSidecar: false,
          sidecarId: null,
        });
      });
    }

    projects.sort((a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: "base" }));
    return projects;
  }
}
