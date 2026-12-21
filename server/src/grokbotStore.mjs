import fs from "node:fs";
import path from "node:path";
import { execFile } from "node:child_process";

const GROKBOT_CONV_PREFIX = "grokbot_";
const GROKBOT_PROJ_PREFIX = "grokbot_proj_";
const PLACEHOLDER_BOT_KEY = "connect";

function encodeBotKey(rawId) {
  return String(rawId || "").replace(/[^A-Za-z0-9_-]/g, "_");
}

function findGrokbotCli() {
  if (process.env.SAUMA_GROKBOT_CLI && fs.existsSync(process.env.SAUMA_GROKBOT_CLI)) {
    return { command: process.execPath, prefixArgs: [process.env.SAUMA_GROKBOT_CLI] };
  }
  if (process.platform === "win32" && process.env.APPDATA) {
    const jsEntry = path.join(
      process.env.APPDATA,
      "npm",
      "node_modules",
      "grokbot-bridge",
      "dist",
      "cli.js"
    );
    if (fs.existsSync(jsEntry)) {
      return { command: process.execPath, prefixArgs: [jsEntry] };
    }
  }
  const pathEnv = process.env.PATH || "";
  const dirs = pathEnv.split(path.delimiter).filter(Boolean);
  const exts = process.platform === "win32" ? [".cmd", ".exe", ".bat"] : [""];
  for (const dir of dirs) {
    for (const ext of exts) {
      const candidate = path.join(dir, "grokbot" + ext);
      if (fs.existsSync(candidate)) {
        return { command: candidate, prefixArgs: [] };
      }
    }
  }
  return null;
}

function runProcess(command, args, timeoutMs = 20000) {
  return new Promise((resolve, reject) => {
    const isBatch = process.platform === "win32" && /\.(cmd|bat)$/i.test(command);
    const exe = isBatch ? process.env.ComSpec || "cmd.exe" : command;
    const finalArgs = isBatch ? ["/d", "/s", "/c", command, ...args] : args;
    execFile(
      exe,
      finalArgs,
      { timeout: timeoutMs, windowsHide: true, maxBuffer: 16 * 1024 * 1024 },
      (err, stdout, stderr) => {
        if (err) {
          const msg = (stderr || stdout || err.message || "").toString().trim();
          reject(new Error(msg || "grokbot command failed"));
          return;
        }
        resolve(stdout.toString());
      }
    );
  });
}

export class GrokbotStore {
  constructor(options = {}) {
    this.cdpPort = Number(options.cdpPort || process.env.GROKBOT_CDP_PORT || 9333);
    this.runner = options.runner || null; // optional async (args[]) => parsedJson
    this.cdpCheck = options.cdpCheck || null; // optional async () => boolean
    this.isInstalledOverride =
      options.installed !== undefined ? Boolean(options.installed) : null;
    this.logBuffer = options.logBuffer || null;
    this.botsCache = { at: 0, connected: false, bots: [] };
    this.botIdByKey = new Map(); // encodedKey -> real bot.id
  }

  static isGrokbotSessionId(id) {
    return typeof id === "string" && id.startsWith(GROKBOT_CONV_PREFIX);
  }

  static isGrokbotProjectId(id) {
    return typeof id === "string" && id.startsWith(GROKBOT_PROJ_PREFIX);
  }

  isInstalled() {
    if (this.isInstalledOverride !== null) return this.isInstalledOverride;
    if (this.runner) return true;
    return Boolean(findGrokbotCli());
  }

  async _isCdpOpen() {
    if (this.cdpCheck) {
      return Boolean(await this.cdpCheck());
    }
    try {
      const res = await fetch(`http://127.0.0.1:${this.cdpPort}/json/list`, {
        signal: AbortSignal.timeout(600),
      });
      if (!res.ok) return false;
      const targets = await res.json();
      return Array.isArray(targets) && targets.length > 0;
    } catch {
      return false;
    }
  }

  async _execJson(args, timeoutMs = 20000) {
    if (this.runner) {
      return await this.runner(args);
    }
    const cli = findGrokbotCli();
    if (!cli) {
      throw new Error("grokbot CLI is not installed on this computer.");
    }
    const out = await runProcess(
      cli.command,
      [...cli.prefixArgs, ...args, "--json"],
      timeoutMs
    );
    return JSON.parse(out.trim() || "{}");
  }

  async _getBots({ force = false } = {}) {
    if (!this.isInstalled()) return { connected: false, bots: [] };
    const now = Date.now();
    if (!force && now - this.botsCache.at < 4000) {
      return this.botsCache;
    }

    const cdpOpen = await this._isCdpOpen();
    if (!cdpOpen) {
      this.botsCache = { at: now, connected: false, bots: [] };
      return this.botsCache;
    }

    try {
      const res = await this._execJson(["bots"], 8000);
      const list = Array.isArray(res) ? res : Array.isArray(res?.bots) ? res.bots : [];
      const visible = list.filter((b) => b && b.id && !b.hidden);
      for (const b of visible) {
        this.botIdByKey.set(encodeBotKey(b.id), b.id);
      }
      this.botsCache = { at: now, connected: true, bots: visible };
      return this.botsCache;
    } catch {
      this.botsCache = { at: now, connected: false, bots: [] };
      return this.botsCache;
    }
  }

  async listProjects() {
    if (!this.isInstalled()) return [];
    const { connected, bots } = await this._getBots();
    if (!connected || bots.length === 0) {
      return [
        {
          id: `${GROKBOT_PROJ_PREFIX}${PLACEHOLDER_BOT_KEY}`,
          name: "Grok Bot Desktop",
          folders: [],
          agentId: "grok-bot",
          isSidecar: false,
          sidecarId: null,
        },
      ];
    }
    return bots.map((b) => ({
      id: `${GROKBOT_PROJ_PREFIX}${encodeBotKey(b.id)}`,
      name: b.name || b.id,
      folders: [],
      agentId: "grok-bot",
      isSidecar: false,
      sidecarId: null,
    }));
  }

  _botToConversation(bot) {
    const key = encodeBotKey(bot.id);
    this.botIdByKey.set(key, bot.id);
    const ts = bot.lastActivity || new Date().toISOString();
    return {
      id: `${GROKBOT_CONV_PREFIX}${key}`,
      metadata: {
        createTime: ts,
        projectId: `${GROKBOT_PROJ_PREFIX}${key}`,
        agentId: "grok-bot",
      },
      annotations: {
        title: bot.name || "Grok Bot",
        pinned: false,
        starred: false,
        archived: false,
      },
      state: {
        summary: bot.preview || bot.description || bot.name || "Grok Bot",
        runState: bot.running ? "RUN_STATE_RUNNING" : "RUN_STATE_IDLE",
        updateTime: ts,
      },
    };
  }

  _placeholderConversation() {
    const now = new Date().toISOString();
    return {
      id: `${GROKBOT_CONV_PREFIX}${PLACEHOLDER_BOT_KEY}`,
      metadata: {
        createTime: now,
        projectId: `${GROKBOT_PROJ_PREFIX}${PLACEHOLDER_BOT_KEY}`,
        agentId: "grok-bot",
      },
      annotations: {
        title: "Grok Bot Desktop",
        pinned: false,
        starred: false,
        archived: false,
      },
      state: {
        summary: "Send a message to launch & connect Grok Bot Desktop",
        runState: "RUN_STATE_IDLE",
        updateTime: now,
      },
    };
  }

  async listConversations({ projectId } = {}) {
    if (!this.isInstalled()) return [];
    if (projectId && !GrokbotStore.isGrokbotProjectId(projectId)) {
      return [];
    }
    const { connected, bots } = await this._getBots();
    if (!connected || bots.length === 0) {
      const ph = this._placeholderConversation();
      if (projectId && ph.metadata.projectId !== projectId) return [];
      return [ph];
    }
    return bots
      .map((b) => this._botToConversation(b))
      .filter((c) => !projectId || c.metadata.projectId === projectId);
  }

  async getConversationDetail(convId) {
    if (!GrokbotStore.isGrokbotSessionId(convId)) return null;
    const key = convId.slice(GROKBOT_CONV_PREFIX.length);

    const { connected, bots } = await this._getBots();
    if (key === PLACEHOLDER_BOT_KEY && (!connected || bots.length === 0)) {
      return {
        conversation: this._placeholderConversation(),
        messages: [
          {
            id: "grokbot-welcome",
            stepIndex: 0,
            role: "assistant",
            text: "**Grok Bot Desktop** is installed on this computer, but its local bridge port (`9333`) is not open yet.\n\n- Make sure **Grok Bot** is signed in on your desktop.\n- Send any message below (or run `grokbot launch` on your PC) and Sauma Bridge will automatically launch Grok Bot with its local bridge port enabled.",
            attachments: [],
            toolCalls: [],
            isComplete: true,
            createdAt: new Date().toISOString(),
          },
        ],
      };
    }

    // If user opened placeholder after Grok Bot connected, transparently show the first bot
    const targetBot =
      bots.find((b) => encodeBotKey(b.id) === key) ||
      (key === PLACEHOLDER_BOT_KEY ? bots[0] : null);
    if (!targetBot) return null;

    const realId = this.botIdByKey.get(encodeBotKey(targetBot.id)) || targetBot.id;
    let rawMessages = [];
    try {
      const readRes = await this._execJson(["read", realId, "--limit", "60"], 15000);
      rawMessages = Array.isArray(readRes?.messages) ? readRes.messages : [];
    } catch (err) {
      rawMessages = [
        {
          key: "grokbot-err",
          role: "assistant",
          text: `Could not read Grok Bot messages: ${err.message}`,
          at: new Date().toISOString(),
        },
      ];
    }

    const messages = rawMessages.map((m, idx) => ({
      id: m.key || `gb-${idx}`,
      stepIndex: idx,
      role: m.role === "user" ? "user" : "assistant",
      text: String(m.text || ""),
      attachments: [],
      toolCalls: [],
      model: "grok-bot",
      createdAt: m.at || null,
      isComplete: !m.streaming,
    }));

    return {
      conversation: this._botToConversation(targetBot),
      messages,
    };
  }

  async sendMessage({ conversationId, promptText, attachmentPaths = [] } = {}) {
    if (!GrokbotStore.isGrokbotSessionId(conversationId)) {
      const err = new Error(`Invalid Grok Bot conversation: ${conversationId}`);
      err.statusCode = 404;
      throw err;
    }

    let { connected, bots } = await this._getBots({ force: true });
    if (!connected) {
      await this._execJson(["launch"], 25000);
      const refreshed = await this._getBots({ force: true });
      connected = refreshed.connected;
      bots = refreshed.bots;
    }
    if (!bots.length) {
      const err = new Error(
        "Grok Bot Desktop is not signed in or its main window is not ready yet."
      );
      err.statusCode = 503;
      throw err;
    }

    const key = conversationId.slice(GROKBOT_CONV_PREFIX.length);
    const targetBot =
      bots.find((b) => encodeBotKey(b.id) === key) || bots[0];
    const realId = this.botIdByKey.get(encodeBotKey(targetBot.id)) || targetBot.id;

    const sendArgs = ["send", realId];
    for (const filePath of attachmentPaths) {
      if (filePath && fs.existsSync(filePath)) {
        sendArgs.push("--file", filePath);
      }
    }
    sendArgs.push(String(promptText || " "));

    await this._execJson(sendArgs, 30000);
    this.botsCache.at = 0; // bust cache so next poll picks up running state immediately
    this.logBuffer?.push("INFO", `Sent message to Grok Bot '${targetBot.name}'`);
    return { ok: true };
  }
}
