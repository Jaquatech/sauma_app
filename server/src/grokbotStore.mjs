import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFile, execFileSync } from "node:child_process";

const GROKBOT_CONV_PREFIX = "grokbot_";
const GROKBOT_PROJ_PREFIX = "grokbot_proj_";
const PLACEHOLDER_BOT_KEY = "connect";
const BASE32_ALPHABET = "abcdefghijklmnopqrstuvwxyz234567";

function encodeBotKey(rawId) {
  return String(rawId || "").replace(/[^A-Za-z0-9_-]/g, "_");
}

export function encodeBase32Key(utf8Str) {
  const buf = Buffer.from(String(utf8Str), "utf8");
  let bits = 0;
  let value = 0;
  let out = "";
  for (const byte of buf) {
    value = (value << 8) | byte;
    bits += 8;
    while (bits >= 5) {
      out += BASE32_ALPHABET[(value >>> (bits - 5)) & 0x1f];
      bits -= 5;
    }
  }
  if (bits > 0) {
    out += BASE32_ALPHABET[(value << (5 - bits)) & 0x1f];
  }
  return out;
}

export function decodeBase32Key(b32) {
  let bits = 0;
  let value = 0;
  const out = [];
  for (const ch of String(b32 || "").toLowerCase()) {
    const idx = BASE32_ALPHABET.indexOf(ch);
    if (idx === -1) continue;
    value = (value << 5) | idx;
    bits += 5;
    if (bits >= 8) {
      out.push((value >>> (bits - 8)) & 0xff);
      bits -= 8;
    }
  }
  return Buffer.from(out).toString("utf8");
}

function discoverGrokbotPersistenceDir() {
  if (
    process.env.SAUMA_GROKBOT_PERSISTENCE_DIR &&
    fs.existsSync(process.env.SAUMA_GROKBOT_PERSISTENCE_DIR)
  ) {
    return process.env.SAUMA_GROKBOT_PERSISTENCE_DIR;
  }
  const candidates = [];
  if (process.platform === "win32") {
    const appData = process.env.APPDATA || path.join(os.homedir(), "AppData", "Roaming");
    candidates.push(path.join(appData, "Grok Bot", "sand-client-persistence"));
  } else if (process.platform === "darwin") {
    candidates.push(
      path.join(
        os.homedir(),
        "Library",
        "Application Support",
        "Grok Bot",
        "sand-client-persistence"
      )
    );
  } else {
    const xdg = process.env.XDG_CONFIG_HOME || path.join(os.homedir(), ".config");
    candidates.push(path.join(xdg, "Grok Bot", "sand-client-persistence"));
  }
  return candidates.find((p) => fs.existsSync(p)) || null;
}

let cachedGrokbotAppPath = null;

function findGrokbotAppExe() {
  if (process.env.GROKBOT_APP && fs.existsSync(process.env.GROKBOT_APP)) {
    return process.env.GROKBOT_APP;
  }
  if (cachedGrokbotAppPath && fs.existsSync(cachedGrokbotAppPath)) {
    return cachedGrokbotAppPath;
  }

  const candidates = [];
  if (process.platform === "win32") {
    const local = process.env.LOCALAPPDATA || path.join(os.homedir(), "AppData", "Local");
    const pf = process.env.ProgramFiles || "C:\\Program Files";
    candidates.push(
      path.join(local, "Programs", "Grok Bot", "Grok Bot.exe"),
      path.join(pf, "Grok Bot", "Grok Bot.exe"),
      "C:\\DevTools\\GrokBot\\Grok Bot\\Grok Bot.exe",
      "C:\\Tools\\GrokBot\\Grok Bot\\Grok Bot.exe"
    );
  } else if (process.platform === "darwin") {
    candidates.push(
      "/Applications/Grok Bot.app",
      path.join(os.homedir(), "Applications", "Grok Bot.app")
    );
  } else {
    candidates.push("/opt/Grok Bot/grok-bot", "/usr/bin/grok-bot", "/usr/local/bin/grok-bot");
  }

  const direct = candidates.find((p) => fs.existsSync(p));
  if (direct) {
    cachedGrokbotAppPath = direct;
    return direct;
  }

  if (process.platform === "win32") {
    try {
      const out = execFileSync(
        "powershell.exe",
        [
          "-NoProfile",
          "-Command",
          "(Get-Process -Name 'Grok Bot' -ErrorAction SilentlyContinue | Where-Object { $_.Path } | Select-Object -First 1).Path",
        ],
        { timeout: 3000, windowsHide: true, encoding: "utf8" }
      ).trim();
      if (out && fs.existsSync(out)) {
        cachedGrokbotAppPath = out;
        return out;
      }
    } catch {
      // ignore
    }
  }

  return null;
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

function runProcess(command, args, timeoutMs = 20000, extraEnv = {}) {
  return new Promise((resolve, reject) => {
    const isBatch = process.platform === "win32" && /\.(cmd|bat)$/i.test(command);
    const exe = isBatch ? process.env.ComSpec || "cmd.exe" : command;
    const finalArgs = isBatch ? ["/d", "/s", "/c", command, ...args] : args;
    execFile(
      exe,
      finalArgs,
      {
        timeout: timeoutMs,
        windowsHide: true,
        maxBuffer: 16 * 1024 * 1024,
        env: { ...process.env, ...extraEnv },
      },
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

function isoFromMs(ms) {
  return typeof ms === "number" && ms > 0 ? new Date(ms).toISOString() : null;
}

function extractCardLabel(obj) {
  if (!obj || typeof obj !== "object") return "";
  for (const k of ["title", "summary", "text", "content", "prompt", "label", "name"]) {
    if (typeof obj[k] === "string" && obj[k].trim()) {
      return obj[k].trim().slice(0, 500);
    }
  }
  return "";
}

function parsePersistenceEntry(entry, idx) {
  if (!entry || typeof entry !== "object") return null;
  if (entry.kind === "tool-call" || entry.kind === "feedback" || entry.kind === "notice") {
    return null;
  }

  let role = "assistant";
  let text = "";

  if (entry.kind === "message") {
    role = entry.role === "user" ? "user" : "assistant";
    text = String(entry.content || "").trim();
  } else if (entry.kind === "user-attachment") {
    role = "user";
    const fname = entry.file_name || path.basename(String(entry.file_path || "attachment"));
    const sizeInfo = entry.secondaryText ? ` (${entry.secondaryText})` : "";
    text = `[Attached: ${fname}${sizeInfo}]`;
  } else if (entry.kind === "send-message" && entry.message) {
    const m = entry.message;
    role = "assistant";
    if (m.type === "text") {
      text = String(m.content || "").trim();
    } else if (m.type === "attachment") {
      const fname = m.file_name || m.alt || "attachment";
      text = `[Attachment: ${fname}]${m.url && !String(m.url).startsWith("file://") ? " " + m.url : ""}`;
    } else if (m.type === "widget" && m.widget) {
      const opts = (m.widget.options || []).map((o) => o?.label).filter(Boolean);
      text =
        String(m.widget.prompt || "").trim() +
        (opts.length ? `\n\nOptions:\n- ${opts.join("\n- ")}` : "");
    } else if (m.type === "cursor-agent") {
      text = `[Task] ${m.title || m.bcId || "Background task"}`;
    } else {
      const lbl = extractCardLabel(m);
      text = lbl ? `[${m.type || "card"}] ${lbl}` : "";
    }
  } else {
    const lbl = extractCardLabel(entry);
    if (!lbl) return null;
    text = `[${entry.kind}] ${lbl}`;
  }

  if (!text) return null;

  return {
    id: String(entry.id || `gb-disk-${idx}`),
    stepIndex: idx,
    role,
    text,
    attachments: [],
    toolCalls: [],
    model: "grok-bot",
    createdAt: isoFromMs(entry.timestampMs),
    isComplete: !entry.isStreaming,
  };
}

export class GrokbotStore {
  constructor(options = {}) {
    this.cdpPort = Number(options.cdpPort || process.env.GROKBOT_CDP_PORT || 9333);
    this.runner = options.runner || null; // optional async (args[]) => parsedJson
    this.cdpCheck = options.cdpCheck || null; // optional async () => boolean
    this.persistenceDir =
      options.persistenceDir !== undefined
        ? options.persistenceDir
        : discoverGrokbotPersistenceDir();
    this.isInstalledOverride =
      options.installed !== undefined ? Boolean(options.installed) : null;
    this.logBuffer = options.logBuffer || null;
    this.botsCache = { at: 0, connected: false, bots: [] };
    this.diskIndexCache = { at: 0, rosterFiles: [], transcriptByBotId: new Map() };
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
    return Boolean(findGrokbotCli() || this.persistenceDir || findGrokbotAppExe());
  }

  _scanPersistenceFiles() {
    const dir = this.persistenceDir;
    if (!dir || !fs.existsSync(dir)) {
      return { rosterFiles: [], transcriptByBotId: new Map() };
    }
    const now = Date.now();
    if (now - this.diskIndexCache.at < 3000) {
      return this.diskIndexCache;
    }
    const rosterFiles = [];
    const transcriptByBotId = new Map();
    try {
      for (const fname of fs.readdirSync(dir)) {
        if (!fname.endsWith(".blob")) continue;
        const fullPath = path.join(dir, fname);
        const decodedKey = decodeBase32Key(fname.slice(0, -5));
        if (decodedKey.endsWith(".roster.last-roster")) {
          const st = fs.statSync(fullPath);
          rosterFiles.push({ fullPath, mtimeMs: st.mtimeMs });
        } else if (decodedKey.includes(".transcript.replicas.")) {
          const botId = decodedKey.split(".transcript.replicas.")[1];
          if (botId) {
            transcriptByBotId.set(botId, fullPath);
          }
        }
      }
      rosterFiles.sort((a, b) => b.mtimeMs - a.mtimeMs);
    } catch {
      // ignore
    }
    this.diskIndexCache = { at: now, rosterFiles, transcriptByBotId };
    return this.diskIndexCache;
  }

  _readBotsFromDisk() {
    const { rosterFiles } = this._scanPersistenceFiles();
    if (rosterFiles.length === 0) return [];
    const seen = new Set();
    const bots = [];

    for (const rf of rosterFiles) {
      try {
        const parsed = JSON.parse(fs.readFileSync(rf.fullPath, "utf8"));
        const rows = Array.isArray(parsed?.value?.rows) ? parsed.value.rows : [];
        for (const r of rows) {
          if (!r || !r.id || r.isGroup || r.isHiddenFromSidebar || r.isRemovedFromSidebar) {
            continue;
          }
          if (seen.has(r.id)) continue;
          seen.add(r.id);

          const activityMs = Number(r.lastActivityAt || r.updatedAt || r.createdAt || 0);
          const preview =
            r.lastEntry?.text ||
            r.lastEntry?.sessionPreview?.text ||
            r.lastMessagePreview ||
            r.description ||
            "";
          this.botIdByKey.set(encodeBotKey(r.id), r.id);
          bots.push({
            id: String(r.id),
            name: String(r.name || r.id),
            description: String(r.description || ""),
            hidden: false,
            running: Boolean(r.isRunning || r.isRunningTurn || r.isComposingMessage),
            unread: Number(r.unreadCount || 0),
            lastActivity: isoFromMs(activityMs) || new Date(rf.mtimeMs).toISOString(),
            activityMs,
            preview: String(preview || ""),
          });
        }
      } catch {
        // ignore malformed blob
      }
    }

    bots.sort((a, b) => (b.activityMs || 0) - (a.activityMs || 0));
    return bots;
  }

  _readMessagesFromDisk(botId) {
    const { transcriptByBotId } = this._scanPersistenceFiles();
    const filePath = transcriptByBotId.get(botId);
    if (!filePath || !fs.existsSync(filePath)) return [];
    try {
      const parsed = JSON.parse(fs.readFileSync(filePath, "utf8"));
      const entries = Array.isArray(parsed?.value?.entries) ? parsed.value.entries : [];
      const msgs = [];
      for (const e of entries) {
        const msg = parsePersistenceEntry(e, msgs.length);
        if (msg) {
          // Merge consecutive user-attachment + user message in same batchId if desired, or keep sequential
          msgs.push(msg);
        }
      }
      return msgs.slice(-80).map((m, idx) => ({ ...m, stepIndex: idx }));
    } catch {
      return [];
    }
  }

  async _isCdpOpen() {
    if (this.cdpCheck) {
      return Boolean(await this.cdpCheck());
    }
    try {
      const res = await fetch(`http://127.0.0.1:${this.cdpPort}/json/list`, {
        signal: AbortSignal.timeout(500),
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
    const extraEnv = {};
    const appExe = findGrokbotAppExe();
    if (appExe) {
      extraEnv.GROKBOT_APP = appExe;
    }
    const out = await runProcess(
      cli.command,
      [...cli.prefixArgs, ...args, "--json"],
      timeoutMs,
      extraEnv
    );
    return JSON.parse(out.trim() || "{}");
  }

  async _getBots({ force = false } = {}) {
    if (!this.isInstalled()) return { connected: false, bots: [] };
    const now = Date.now();
    if (!force && now - this.botsCache.at < 3500) {
      return this.botsCache;
    }

    const cdpOpen = await this._isCdpOpen();
    if (cdpOpen) {
      try {
        const res = await this._execJson(["bots"], 8000);
        const list = Array.isArray(res) ? res : Array.isArray(res?.bots) ? res.bots : [];
        const visible = list
          .filter((b) => b && b.id && !b.hidden)
          .sort(
            (a, b) =>
              (Date.parse(b.lastActivity || "") || 0) -
              (Date.parse(a.lastActivity || "") || 0)
          );
        if (visible.length > 0) {
          for (const b of visible) {
            this.botIdByKey.set(encodeBotKey(b.id), b.id);
          }
          this.botsCache = { at: now, connected: true, bots: visible };
          return this.botsCache;
        }
      } catch {
        // Fall back to disk roster below
      }
    }

    const diskBots = this._readBotsFromDisk();
    this.botsCache = { at: now, connected: cdpOpen, bots: diskBots };
    return this.botsCache;
  }

  async listProjects() {
    if (!this.isInstalled()) return [];
    const { bots } = await this._getBots();
    if (bots.length === 0) {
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
        summary: "Open Grok Bot Desktop and sign in to view your Bots",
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
    const { bots } = await this._getBots();
    if (bots.length === 0) {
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
    if (key === PLACEHOLDER_BOT_KEY && bots.length === 0) {
      return {
        conversation: this._placeholderConversation(),
        messages: [
          {
            id: "grokbot-welcome",
            stepIndex: 0,
            role: "assistant",
            text: "**Grok Bot Desktop** is installed on this computer.\n\n- Make sure **Grok Bot** is signed in on your desktop so your Bots sync locally.\n- Send any message below to launch Grok Bot with its local bridge port enabled.",
            attachments: [],
            toolCalls: [],
            isComplete: true,
            createdAt: new Date().toISOString(),
          },
        ],
      };
    }

    const targetBot =
      bots.find((b) => encodeBotKey(b.id) === key) ||
      (key === PLACEHOLDER_BOT_KEY ? bots[0] : null);
    if (!targetBot) return null;

    const realId = this.botIdByKey.get(encodeBotKey(targetBot.id)) || targetBot.id;

    // 1. Prefer live CDP read when debug port 9333 is open
    if (connected) {
      try {
        const readRes = await this._execJson(["read", realId, "--limit", "80"], 15000);
        const rawMessages = Array.isArray(readRes?.messages) ? readRes.messages : [];
        if (rawMessages.length > 0) {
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
      } catch {
        // Fall through to disk transcript replica
      }
    }

    // 2. Read full conversation directly from Grok Bot's sand-client-persistence replica on disk
    const diskMessages = this._readMessagesFromDisk(realId);
    return {
      conversation: this._botToConversation(targetBot),
      messages: diskMessages,
    };
  }

  async sendMessage({ conversationId, promptText, attachmentPaths = [] } = {}) {
    if (!GrokbotStore.isGrokbotSessionId(conversationId)) {
      const err = new Error(`Invalid Grok Bot conversation: ${conversationId}`);
      err.statusCode = 404;
      throw err;
    }

    const cdpOpen = await this._isCdpOpen();
    if (!cdpOpen) {
      await this._execJson(["launch"], 30000);
    }

    const refreshed = await this._getBots({ force: true });
    const bots = refreshed.bots;
    if (!bots.length) {
      const err = new Error(
        "Grok Bot Desktop is not signed in or its main window is not ready yet."
      );
      err.statusCode = 503;
      throw err;
    }

    const key = conversationId.slice(GROKBOT_CONV_PREFIX.length);
    const targetBot = bots.find((b) => encodeBotKey(b.id) === key) || bots[0];
    const realId = this.botIdByKey.get(encodeBotKey(targetBot.id)) || targetBot.id;

    const sendArgs = ["send", realId];
    for (const filePath of attachmentPaths) {
      if (filePath && fs.existsSync(filePath)) {
        sendArgs.push("--file", filePath);
      }
    }
    sendArgs.push(String(promptText || " "));

    await this._execJson(sendArgs, 30000);
    this.botsCache.at = 0;
    this.diskIndexCache.at = 0;
    this.logBuffer?.push("INFO", `Sent message to Grok Bot '${targetBot.name}'`);
    return { ok: true };
  }
}
