import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawn } from "node:child_process";

const CLAUDE_CONV_PREFIX = "claude_";
const CLAUDE_PROJ_PREFIX = "claude_proj_";

const EPHEMERAL_SLUG_RE =
  /-wt-|AppData-Local-Temp|local-agent-mode-sessions-skills-plugin|-scratchpad$/i;

function decodeHtmlEntities(str) {
  if (!str) return "";
  return String(str)
    .replace(/&#39;/g, "'")
    .replace(/&#x27;/gi, "'")
    .replace(/&quot;/g, '"')
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&amp;/g, "&");
}

/**
 * Unwraps Claude Desktop local-agent `<wake ...><project ...><message ...>...</message>` XML
 * wrappers (or slash-command wrappers) into clean human prompt text.
 */
export function cleanClaudeUserText(raw) {
  if (!raw || typeof raw !== "string") return "";
  let text = raw.trim();
  if (!text) return "";

  if (text.startsWith("<wake ")) {
    // Prefer trigger="true" human message if present, else last <message ...>...</message>
    const triggerMatch = text.match(
      /<message\b[^>]*\btrigger="true"[^>]*>([\s\S]*?)<\/message>/i
    );
    if (triggerMatch && triggerMatch[1]) {
      return decodeHtmlEntities(triggerMatch[1]).trim();
    }
    const allMsgs = [...text.matchAll(/<message\b[^>]*>([\s\S]*?)<\/message>/gi)];
    if (allMsgs.length > 0) {
      return decodeHtmlEntities(allMsgs[allMsgs.length - 1][1]).trim();
    }
    // Strip remaining XML tags as fallback
    return decodeHtmlEntities(text.replace(/<[^>]+>/g, " ")).replace(/\s+/g, " ").trim();
  }

  if (text.startsWith("<relay ") || text.startsWith("<task-notification")) {
    return decodeHtmlEntities(text.replace(/<[^>]+>/g, " ")).replace(/\s+/g, " ").trim();
  }

  return text;
}

function crossPlatformBasename(p) {
  const parts = String(p || "").replace(/\\/g, "/").replace(/\/+$/, "").split("/").filter(Boolean);
  return parts[parts.length - 1] || String(p || "");
}

function summarizeToolInput(input) {
  if (!input || typeof input !== "object") return "";
  const candidate =
    input.file_path ||
    input.path ||
    input.command ||
    input.pattern ||
    input.query ||
    input.url ||
    input.description ||
    "";
  if (!candidate) return "";
  const s = String(candidate).trim();
  if (s.includes("/") || s.includes("\\")) {
    const base = crossPlatformBasename(s);
    if (base && base.length <= 48) return base;
  }
  return s.length > 64 ? s.slice(0, 61) + "..." : s;
}

function readHeadBytes(filePath, maxBytes = 24576) {
  let fd;
  try {
    fd = fs.openSync(filePath, "r");
    const buf = Buffer.alloc(maxBytes);
    const bytesRead = fs.readSync(fd, buf, 0, maxBytes, 0);
    return buf.subarray(0, bytesRead).toString("utf8");
  } catch {
    return "";
  } finally {
    if (fd !== undefined) {
      try {
        fs.closeSync(fd);
      } catch {
        // ignore
      }
    }
  }
}

function findClaudeExecutable() {
  if (process.env.SAUMA_CLAUDE_EXE && fs.existsSync(process.env.SAUMA_CLAUDE_EXE)) {
    return process.env.SAUMA_CLAUDE_EXE;
  }
  if (process.platform === "win32" && process.env.APPDATA) {
    const cmdPath = path.join(process.env.APPDATA, "npm", "claude.cmd");
    if (fs.existsSync(cmdPath)) return cmdPath;
    const exePath = path.join(process.env.APPDATA, "npm", "claude.exe");
    if (fs.existsSync(exePath)) return exePath;
  }
  const pathEnv = process.env.PATH || "";
  const dirs = pathEnv.split(path.delimiter).filter(Boolean);
  const exts =
    process.platform === "win32" ? [".cmd", ".exe", ".bat"] : [""];
  for (const dir of dirs) {
    for (const ext of exts) {
      const candidate = path.join(dir, "claude" + ext);
      if (fs.existsSync(candidate)) return candidate;
    }
  }
  return null;
}

function quoteWinCmdArg(arg) {
  const s = String(arg);
  if (!/[\s"&|<>^()]/.test(s)) return s;
  return `"${s.replace(/"/g, '""')}"`;
}

export function parseClaudeTranscriptText(jsonlText) {
  if (!jsonlText) return [];
  const lines = jsonlText.split(/\r?\n/);
  const messages = [];
  let pendingAssistant = null;
  let stepCounter = 0;

  const flushAssistant = () => {
    if (!pendingAssistant) return;
    if (
      pendingAssistant.text.trim() ||
      (pendingAssistant.thinking && pendingAssistant.thinking.trim()) ||
      pendingAssistant.toolCalls.length > 0
    ) {
      pendingAssistant.text = pendingAssistant.text.trim();
      if (pendingAssistant.thinking) {
        pendingAssistant.thinking = pendingAssistant.thinking.trim();
      }
      messages.push(pendingAssistant);
    }
    pendingAssistant = null;
  };

  for (const line of lines) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    let obj;
    try {
      obj = JSON.parse(trimmed);
    } catch {
      continue;
    }
    if (!obj || obj.isSidechain) continue;

    if (obj.type === "user" && !obj.isMeta) {
      const content = obj.message?.content;
      let userText = "";
      if (typeof content === "string") {
        userText = cleanClaudeUserText(content);
      } else if (Array.isArray(content)) {
        const textBlocks = content
          .filter((b) => b && b.type === "text" && typeof b.text === "string")
          .map((b) => cleanClaudeUserText(b.text))
          .filter(Boolean);
        userText = textBlocks.join("\n").trim();
      }
      if (!userText) continue;

      flushAssistant();
      const idx = stepCounter++;
      messages.push({
        id: obj.uuid || `claude-u-${idx}`,
        stepIndex: idx,
        role: "user",
        text: userText,
        attachments: [],
        toolCalls: [],
        createdAt: obj.timestamp || null,
        isComplete: true,
      });
      continue;
    }

    if (obj.type === "assistant") {
      const blocks = Array.isArray(obj.message?.content) ? obj.message.content : [];
      if (blocks.length === 0) continue;

      if (!pendingAssistant) {
        const idx = stepCounter++;
        pendingAssistant = {
          id: obj.uuid || `claude-a-${idx}`,
          stepIndex: idx,
          role: "assistant",
          text: "",
          thinking: "",
          attachments: [],
          toolCalls: [],
          model: obj.message?.model || obj.requestedModel || "claude-code",
          createdAt: obj.timestamp || null,
          isComplete: true,
        };
      }

      for (const block of blocks) {
        if (!block || typeof block !== "object") continue;
        if (block.type === "thinking" && block.thinking) {
          pendingAssistant.thinking = pendingAssistant.thinking
            ? `${pendingAssistant.thinking}\n\n${String(block.thinking).trim()}`
            : String(block.thinking).trim();
        } else if (block.type === "tool_use") {
          const tcId = String(block.id || `tc_${pendingAssistant.toolCalls.length + 1}`);
          if (!pendingAssistant.toolCalls.some((t) => t.id === tcId)) {
            pendingAssistant.toolCalls.push({
              id: tcId,
              name: String(block.name || "tool"),
              summary: summarizeToolInput(block.input),
            });
          }
        } else if (block.type === "text" && block.text) {
          pendingAssistant.text = pendingAssistant.text
            ? `${pendingAssistant.text}\n\n${String(block.text).trim()}`
            : String(block.text).trim();
        }
      }
    }
  }

  flushAssistant();
  return messages;
}

export class ClaudeStore {
  constructor(options = {}) {
    this.claudeDir =
      options.claudeDir ||
      process.env.SAUMA_CLAUDE_DIR ||
      path.join(os.homedir(), ".claude");
    this.projectsRoot = path.join(this.claudeDir, "projects");
    this.logBuffer = options.logBuffer || null;
    this.sessionMetaCache = new Map(); // filePath -> { mtimeMs, size, meta }
    this.annotationsPath = options.annotationsPath || null;
    this.annotationsByConv = new Map();
    this.activeRuns = new Map(); // convId -> ChildProcess
    this._loadAnnotations();
  }

  static isClaudeSessionId(id) {
    return typeof id === "string" && id.startsWith(CLAUDE_CONV_PREFIX);
  }

  static isClaudeProjectId(id) {
    return typeof id === "string" && id.startsWith(CLAUDE_PROJ_PREFIX);
  }

  _loadAnnotations() {
    if (!this.annotationsPath || !fs.existsSync(this.annotationsPath)) return;
    try {
      const raw = JSON.parse(fs.readFileSync(this.annotationsPath, "utf8"));
      for (const [k, v] of Object.entries(raw || {})) {
        this.annotationsByConv.set(k, v);
      }
    } catch {
      // ignore
    }
  }

  _saveAnnotations() {
    if (!this.annotationsPath) return;
    try {
      fs.mkdirSync(path.dirname(this.annotationsPath), { recursive: true });
      const obj = Object.fromEntries(this.annotationsByConv.entries());
      fs.writeFileSync(this.annotationsPath, JSON.stringify(obj, null, 2) + "\n", "utf8");
    } catch {
      // ignore
    }
  }

  _extractSessionSummary(filePath, stat, slug) {
    const cached = this.sessionMetaCache.get(filePath);
    if (cached && cached.mtimeMs === stat.mtimeMs && cached.size === stat.size) {
      return cached.meta;
    }

    const sessionId = path.basename(filePath, ".jsonl");
    const head = readHeadBytes(filePath, 32768);
    const lines = head.split(/\r?\n/);
    let cwd = "";
    let firstPrompt = "";
    let customTitle = "";
    let firstTs = "";

    for (const line of lines) {
      const trimmed = line.trim();
      if (!trimmed) continue;
      let obj;
      try {
        obj = JSON.parse(trimmed);
      } catch {
        continue;
      }
      if (!cwd && obj.cwd && typeof obj.cwd === "string") {
        cwd = obj.cwd;
      }
      if (!firstTs && obj.timestamp) {
        firstTs = obj.timestamp;
      }
      if (obj.customTitle && typeof obj.customTitle === "string") {
        customTitle = obj.customTitle;
      }
      if (!firstPrompt && obj.type === "user" && !obj.isSidechain && !obj.isMeta) {
        const c = obj.message?.content;
        if (typeof c === "string") {
          firstPrompt = cleanClaudeUserText(c);
        } else if (Array.isArray(c)) {
          firstPrompt = c
            .filter((b) => b && b.type === "text")
            .map((b) => cleanClaudeUserText(b.text))
            .filter(Boolean)
            .join(" ");
        }
      }
      if (cwd && firstPrompt) break;
    }

    const meta = {
      sessionId,
      convId: `${CLAUDE_CONV_PREFIX}${sessionId}`,
      projectId: `${CLAUDE_PROJ_PREFIX}${slug}`,
      slug,
      filePath,
      cwd,
      title:
        customTitle ||
        (firstPrompt
          ? firstPrompt.replace(/\s+/g, " ").slice(0, 64)
          : `${slug.replace(/^[A-Za-z]--/, "")} (${sessionId.slice(0, 8)})`),
      summary: firstPrompt ? firstPrompt.replace(/\s+/g, " ").slice(0, 140) : "",
      createTime: firstTs || new Date(stat.birthtimeMs || stat.mtimeMs).toISOString(),
      updateTime: new Date(stat.mtimeMs).toISOString(),
      mtimeMs: stat.mtimeMs,
    };

    this.sessionMetaCache.set(filePath, {
      mtimeMs: stat.mtimeMs,
      size: stat.size,
      meta,
    });
    return meta;
  }

  _scanProjectDirs() {
    if (!fs.existsSync(this.projectsRoot)) return [];
    let entries;
    try {
      entries = fs.readdirSync(this.projectsRoot, { withFileTypes: true });
    } catch {
      return [];
    }

    const groups = [];
    for (const entry of entries) {
      if (!entry.isDirectory()) continue;
      const slug = entry.name;
      if (EPHEMERAL_SLUG_RE.test(slug)) continue;
      if (!/^[A-Za-z0-9_-]+$/.test(slug)) continue;

      const dirPath = path.join(this.projectsRoot, slug);
      let files;
      try {
        files = fs
          .readdirSync(dirPath)
          .filter((f) => f.endsWith(".jsonl"))
          .map((f) => {
            const fp = path.join(dirPath, f);
            const st = fs.statSync(fp);
            return { name: f, fullPath: fp, stat: st };
          })
          .filter((f) => f.stat.size > 0)
          .sort((a, b) => b.stat.mtimeMs - a.stat.mtimeMs);
      } catch {
        continue;
      }
      if (files.length === 0) continue;

      const newestSummary = this._extractSessionSummary(
        files[0].fullPath,
        files[0].stat,
        slug
      );
      let resolvedCwd = newestSummary.cwd;
      if (!resolvedCwd) {
        // Fallback check up to 3 recent sessions for cwd
        for (const f of files.slice(1, 4)) {
          const s = this._extractSessionSummary(f.fullPath, f.stat, slug);
          if (s.cwd) {
            resolvedCwd = s.cwd;
            break;
          }
        }
      }

      // Skip user home root scratch directory if it isn't a real project folder
      const homeNorm = path.resolve(os.homedir()).toLowerCase();
      if (resolvedCwd && path.resolve(resolvedCwd).toLowerCase() === homeNorm) {
        continue;
      }

      const displayName = resolvedCwd
        ? crossPlatformBasename(resolvedCwd)
        : slug.replace(/^[A-Za-z]--/, "").replace(/-/g, "/");

      groups.push({
        id: `${CLAUDE_PROJ_PREFIX}${slug}`,
        slug,
        name: displayName,
        folders: resolvedCwd ? [resolvedCwd] : [],
        agentId: "claude-code",
        isSidecar: false,
        sidecarId: null,
        latestMtimeMs: files[0].stat.mtimeMs,
        files,
      });
    }

    groups.sort((a, b) => b.latestMtimeMs - a.latestMtimeMs);
    return groups;
  }

  listProjects() {
    return this._scanProjectDirs().map((g) => ({
      id: g.id,
      name: g.name,
      folders: g.folders,
      agentId: "claude-code",
      isSidecar: false,
      sidecarId: null,
    }));
  }

  _buildConversationObject(summary) {
    const ann = this.annotationsByConv.get(summary.convId) || {};
    const isRunning = this.activeRuns.has(summary.convId);
    return {
      id: summary.convId,
      metadata: {
        createTime: summary.createTime,
        projectId: summary.projectId,
        agentId: "claude-code",
      },
      annotations: {
        title: ann.title || summary.title,
        pinned: Boolean(ann.pinned),
        starred: Boolean(ann.starred),
        archived: Boolean(ann.archived),
        tags: Array.isArray(ann.tags) ? ann.tags : [],
      },
      state: {
        summary: summary.summary || summary.title,
        runState: isRunning ? "RUN_STATE_RUNNING" : "RUN_STATE_IDLE",
        updateTime: isRunning ? new Date().toISOString() : summary.updateTime,
      },
    };
  }

  listConversations({ projectId, includeArchived = false, limitPerProject = 12 } = {}) {
    const groups = this._scanProjectDirs();
    const out = [];

    for (const g of groups) {
      if (projectId && g.id !== projectId) continue;
      for (const f of g.files.slice(0, limitPerProject)) {
        const summary = this._extractSessionSummary(f.fullPath, f.stat, g.slug);
        const conv = this._buildConversationObject(summary);
        if (!includeArchived && conv.annotations?.archived) continue;
        out.push(conv);
      }
    }

    out.sort((a, b) => (b.state?.updateTime || "").localeCompare(a.state?.updateTime || ""));
    return out;
  }

  _locateSessionFile(convId) {
    if (!ClaudeStore.isClaudeSessionId(convId)) return null;
    const sessionId = convId.slice(CLAUDE_CONV_PREFIX.length);
    if (!/^[A-Za-z0-9_-]+$/.test(sessionId)) return null;
    if (!fs.existsSync(this.projectsRoot)) return null;

    let entries;
    try {
      entries = fs.readdirSync(this.projectsRoot, { withFileTypes: true });
    } catch {
      return null;
    }
    for (const entry of entries) {
      if (!entry.isDirectory()) continue;
      const candidate = path.join(this.projectsRoot, entry.name, `${sessionId}.jsonl`);
      if (fs.existsSync(candidate)) {
        const stat = fs.statSync(candidate);
        return {
          sessionId,
          slug: entry.name,
          filePath: candidate,
          stat,
        };
      }
    }
    return null;
  }

  getConversation(convId) {
    const loc = this._locateSessionFile(convId);
    if (!loc) return null;
    const summary = this._extractSessionSummary(loc.filePath, loc.stat, loc.slug);
    return this._buildConversationObject(summary);
  }

  getTranscriptFingerprint(convId) {
    const loc = this._locateSessionFile(convId);
    if (!loc) return "missing";
    const running = this.activeRuns.has(convId) ? "1" : "0";
    return `${loc.stat.size}:${Math.trunc(loc.stat.mtimeMs)}:${running}`;
  }

  parseMessages(convId) {
    const loc = this._locateSessionFile(convId);
    if (!loc) return [];
    try {
      const content = fs.readFileSync(loc.filePath, "utf8");
      return parseClaudeTranscriptText(content);
    } catch {
      return [];
    }
  }

  updateAnnotations(convId, patch = {}) {
    const loc = this._locateSessionFile(convId);
    if (!loc) return null;
    const current = this.annotationsByConv.get(convId) || {};
    const updated = { ...current, ...patch };
    this.annotationsByConv.set(convId, updated);
    this._saveAnnotations();
    const summary = this._extractSessionSummary(loc.filePath, loc.stat, loc.slug);
    return this._buildConversationObject(summary);
  }

  async sendMessage({ conversationId, promptText, model } = {}) {
    const loc = this._locateSessionFile(conversationId);
    if (!loc) {
      const err = new Error(`Claude session not found: ${conversationId}`);
      err.statusCode = 404;
      throw err;
    }
    if (this.activeRuns.has(conversationId)) {
      const err = new Error("Claude is already processing a turn in this conversation.");
      err.statusCode = 409;
      throw err;
    }

    const claudeBin = findClaudeExecutable();
    if (!claudeBin) {
      const err = new Error("Claude CLI ('claude') was not found on this computer.");
      err.statusCode = 500;
      throw err;
    }

    const summary = this._extractSessionSummary(loc.filePath, loc.stat, loc.slug);
    const cwd = summary.cwd && fs.existsSync(summary.cwd) ? summary.cwd : process.cwd();

    const cliArgs = [
      "-p",
      "--resume",
      loc.sessionId,
      "--output-format",
      "stream-json",
      "--verbose",
    ];
    if (
      model &&
      model !== "default" &&
      !model.startsWith("gemini") &&
      model !== "orchestrator" &&
      model !== "pro" &&
      model !== "flash" &&
      model !== "flash_lite"
    ) {
      cliArgs.push("--model", String(model));
    }
    cliArgs.push(String(promptText));

    const isWinBatch = process.platform === "win32" && /\.(cmd|bat)$/i.test(claudeBin);
    let proc;
    if (isWinBatch) {
      const comspec = process.env.ComSpec || "cmd.exe";
      const cmdLine = `"${quoteWinCmdArg(claudeBin)} ${cliArgs
        .map(quoteWinCmdArg)
        .join(" ")}"`;
      proc = spawn(comspec, ["/d", "/s", "/c", cmdLine], {
        cwd,
        stdio: ["ignore", "pipe", "pipe"],
        windowsVerbatimArguments: true,
        windowsHide: true,
      });
    } else {
      proc = spawn(claudeBin, cliArgs, {
        cwd,
        stdio: ["ignore", "pipe", "pipe"],
        windowsHide: true,
      });
    }

    this.activeRuns.set(conversationId, proc);
    this.logBuffer?.push(
      "INFO",
      `Resumed Claude session ${loc.sessionId} in ${cwd}`
    );

    let stderrText = "";
    proc.stderr?.on("data", (chunk) => {
      stderrText += chunk.toString();
    });
    proc.stdout?.on("data", () => {
      // Drain stdout while Claude writes updates directly to <sessionId>.jsonl
    });
    proc.on("close", (code) => {
      this.activeRuns.delete(conversationId);
      if (code !== 0) {
        this.logBuffer?.push(
          "WARN",
          `Claude session ${loc.sessionId} exited with code ${code}: ${stderrText.trim().slice(0, 200)}`
        );
      } else {
        this.logBuffer?.push("INFO", `Claude session ${loc.sessionId} turn completed`);
      }
    });
    proc.on("error", (err) => {
      this.activeRuns.delete(conversationId);
      this.logBuffer?.push("ERROR", `Claude spawn error: ${err.message}`);
    });

    return { ok: true, mode: "claude-resume" };
  }

  shutdown() {
    for (const proc of this.activeRuns.values()) {
      try {
        proc.kill();
      } catch {
        // ignore
      }
    }
    this.activeRuns.clear();
  }
}
