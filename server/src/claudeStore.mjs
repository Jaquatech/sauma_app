import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawn } from "node:child_process";

const CLAUDE_CONV_PREFIX = "claude_";
const CLAUDE_PROJ_PREFIX = "claude_proj_";

const EPHEMERAL_SLUG_RE =
  /(?:(?:ad-probe-[0-9a-f]+|s1probe-[a-z0-9]+-repo|-scratchpad)$|local-agent-mode-sessions-skills-plugin)/i;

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

export function cleanClaudeUserText(raw) {
  if (!raw || typeof raw !== "string") return "";
  let text = raw.trim();
  if (!text) return "";

  if (text.startsWith("<wake ")) {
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
    return decodeHtmlEntities(text.replace(/<[^>]+>/g, " ")).replace(/\s+/g, " ").trim();
  }

  if (text.startsWith("<relay ") || text.startsWith("<task-notification")) {
    return decodeHtmlEntities(text.replace(/<[^>]+>/g, " ")).replace(/\s+/g, " ").trim();
  }

  return text;
}

function crossPlatformBasename(p) {
  const parts = String(p || "")
    .replace(/\\/g, "/")
    .replace(/\/+$/, "")
    .split("/")
    .filter(Boolean);
  return parts[parts.length - 1] || String(p || "");
}

function normalizeBaseSlug(slug) {
  return String(slug || "").replace(/-wt-.*$/i, "");
}

function folderToSlug(folderPath) {
  return String(folderPath || "")
    .trim()
    .replace(/[\\/]+$/, "")
    .replace(/[^A-Za-z0-9]/g, "-")
    .replace(/^-+|-+$/g, "");
}

function stripWorktreeFolder(folderPath) {
  const s = String(folderPath || "").trim();
  // Convert C:\Tools\nordveil-wt\foo or C:\Tools\poe2_character_builder_worktrees\foo to base if base exists
  const wtMatch = s.match(/^(.*?)(?:-wt|_worktrees)(?:[\\/].*)?$/i);
  if (wtMatch && wtMatch[1] && fs.existsSync(wtMatch[1])) {
    return wtMatch[1];
  }
  return s;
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
  const exts = process.platform === "win32" ? [".cmd", ".exe", ".bat"] : [""];
  for (const dir of dirs) {
    for (const ext of exts) {
      const candidate = path.join(dir, "claude" + ext);
      if (fs.existsSync(candidate)) return candidate;
    }
  }
  return null;
}

function discoverClaudeDesktopDataDir() {
  if (
    process.env.SAUMA_CLAUDE_DESKTOP_DIR &&
    fs.existsSync(process.env.SAUMA_CLAUDE_DESKTOP_DIR)
  ) {
    return process.env.SAUMA_CLAUDE_DESKTOP_DIR;
  }
  if (process.platform === "win32" && process.env.LOCALAPPDATA) {
    const claudeDataRoot = path.join(process.env.LOCALAPPDATA, "Claude-Data");
    if (fs.existsSync(claudeDataRoot)) {
      try {
        const sub = fs
          .readdirSync(claudeDataRoot, { withFileTypes: true })
          .find((d) => d.isDirectory() && /^claude_/i.test(d.name));
        if (sub) return path.join(claudeDataRoot, sub.name);
      } catch {
        // ignore
      }
    }
  }
  if (process.platform === "darwin") {
    const macDir = path.join(os.homedir(), "Library", "Application Support", "Claude");
    if (fs.existsSync(macDir)) return macDir;
  }
  if (process.env.APPDATA) {
    const winDir = path.join(process.env.APPDATA, "Claude");
    if (fs.existsSync(winDir)) return winDir;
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
    this.claudeDesktopDataDir =
      options.claudeDesktopDataDir !== undefined
        ? options.claudeDesktopDataDir
        : discoverClaudeDesktopDataDir();
    this.projectsRoot = path.join(this.claudeDir, "projects");
    this.logBuffer = options.logBuffer || null;
    this.sessionMetaCache = new Map();
    this.desktopMetaCache = { loadedAt: 0, sessionTitles: new Map(), extraFolders: new Map() };
    this.annotationsPath = options.annotationsPath || null;
    this.annotationsByConv = new Map();
    this.activeRuns = new Map();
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

  /**
   * Reads Claude Desktop's `claude-code-sessions` (human-readable titles + cwds),
   * `remote-session-spaces.json` (all registered workspace folders), and `git-worktrees.json`,
   * cached for 5 seconds.
   */
  _loadDesktopMetadata() {
    const now = Date.now();
    if (now - this.desktopMetaCache.loadedAt < 5000) {
      return this.desktopMetaCache;
    }

    const sessionTitles = new Map(); // cliSessionId -> { title, isStarred, isArchived, lastActivityAt, cwd }
    const extraFolders = new Map(); // lowerFolder -> { folder, lastSeenMs }
    const root = this.claudeDesktopDataDir;

    const recordFolder = (rawFolder, tsMs = 0) => {
      if (!rawFolder || typeof rawFolder !== "string") return;
      const cleaned = stripWorktreeFolder(rawFolder.trim());
      if (!cleaned) return;
      if (/local-agent-mode-sessions[\\/]skills-plugin/i.test(cleaned)) return;
      const leaf = crossPlatformBasename(cleaned);
      if (/^(?:ad-probe-|s1probe-|claude-s-)|-scratchpad$/i.test(leaf)) return;
      const homeNorm = path.resolve(os.homedir()).toLowerCase();
      if (cleaned.toLowerCase() === homeNorm) return;
      // Only include folders that exist on disk (or look like valid absolute paths during tests)
      if (!fs.existsSync(cleaned)) return;
      let mtime = tsMs;
      if (!mtime) {
        try {
          mtime = fs.statSync(cleaned).mtimeMs;
        } catch {
          mtime = 0;
        }
      }
      const key = cleaned.replace(/[\\/]+$/, "").toLowerCase();
      const prev = extraFolders.get(key);
      if (!prev || mtime > prev.lastSeenMs) {
        extraFolders.set(key, { folder: cleaned.replace(/[\\/]+$/, ""), lastSeenMs: mtime });
      }
    };

    if (root && fs.existsSync(root)) {
      // 1. claude-code-sessions/<org>/<user>/local_*.json
      const ccsRoot = path.join(root, "claude-code-sessions");
      if (fs.existsSync(ccsRoot)) {
        try {
          for (const orgDir of fs.readdirSync(ccsRoot, { withFileTypes: true })) {
            if (!orgDir.isDirectory()) continue;
            const orgPath = path.join(ccsRoot, orgDir.name);
            for (const userDir of fs.readdirSync(orgPath, { withFileTypes: true })) {
              if (!userDir.isDirectory()) continue;
              const userPath = path.join(orgPath, userDir.name);
              for (const fname of fs.readdirSync(userPath)) {
                if (!fname.startsWith("local_") || !fname.endsWith(".json")) continue;
                try {
                  const rec = JSON.parse(fs.readFileSync(path.join(userPath, fname), "utf8"));
                  const folder = rec.originCwd || rec.cwd;
                  recordFolder(folder, Number(rec.lastActivityAt) || 0);
                  if (rec.cliSessionId) {
                    const cleanTitle =
                      rec.title &&
                      typeof rec.title === "string" &&
                      rec.title !== "Local session (from a project)"
                        ? rec.title.trim()
                        : "";
                    sessionTitles.set(String(rec.cliSessionId), {
                      title: cleanTitle,
                      isStarred: Boolean(rec.isStarred),
                      isArchived: Boolean(rec.isArchived),
                      lastActivityAt: Number(rec.lastActivityAt) || 0,
                      cwd: folder || "",
                    });
                  }
                } catch {
                  // ignore
                }
              }
            }
          }
        } catch {
          // ignore
        }
      }

      // 2. local-agent-mode-sessions/<org>/<user>/remote-session-spaces.json
      const lamsRoot = path.join(root, "local-agent-mode-sessions");
      if (fs.existsSync(lamsRoot)) {
        try {
          for (const orgDir of fs.readdirSync(lamsRoot, { withFileTypes: true })) {
            if (!orgDir.isDirectory()) continue;
            const orgPath = path.join(lamsRoot, orgDir.name);
            for (const userDir of fs.readdirSync(orgPath, { withFileTypes: true })) {
              if (!userDir.isDirectory()) continue;
              const rssFile = path.join(orgPath, userDir.name, "remote-session-spaces.json");
              if (!fs.existsSync(rssFile)) continue;
              try {
                const rss = JSON.parse(fs.readFileSync(rssFile, "utf8"));
                for (const entry of rss.entries || []) {
                  for (const folder of entry.folders || []) {
                    recordFolder(folder, 0);
                  }
                }
              } catch {
                // ignore
              }
            }
          }
        } catch {
          // ignore
        }
      }

      // 3. git-worktrees.json
      const gwtFile = path.join(root, "git-worktrees.json");
      if (fs.existsSync(gwtFile)) {
        try {
          const gwt = JSON.parse(fs.readFileSync(gwtFile, "utf8"));
          for (const [cwdPath, seenMs] of Object.entries(gwt?.untrackedDirGc?.cwds || {})) {
            recordFolder(cwdPath, Number(seenMs) || 0);
          }
        } catch {
          // ignore
        }
      }
    }

    this.desktopMetaCache = { loadedAt: now, sessionTitles, extraFolders };
    return this.desktopMetaCache;
  }

  _extractSessionSummary(filePath, stat, baseSlug) {
    const { sessionTitles } = this._loadDesktopMetadata();
    const sessionId = path.basename(filePath, ".jsonl");
    const desktopRec = sessionTitles.get(sessionId);

    const cached = this.sessionMetaCache.get(filePath);
    if (
      cached &&
      cached.mtimeMs === stat.mtimeMs &&
      cached.size === stat.size &&
      cached.desktopTitle === (desktopRec?.title || "")
    ) {
      return cached.meta;
    }

    const head = readHeadBytes(filePath, 32768);
    const lines = head.split(/\r?\n/);
    let cwd = desktopRec?.cwd || "";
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

    const effectiveCwd = cwd ? stripWorktreeFolder(cwd) : "";
    const resolvedTitle =
      customTitle ||
      desktopRec?.title ||
      (firstPrompt
        ? firstPrompt.replace(/\s+/g, " ").slice(0, 64)
        : `${baseSlug.replace(/^[A-Za-z]--/, "")} (${sessionId.slice(0, 8)})`);

    const updateMs = Math.max(stat.mtimeMs, desktopRec?.lastActivityAt || 0);

    const meta = {
      sessionId,
      convId: `${CLAUDE_CONV_PREFIX}${sessionId}`,
      projectId: `${CLAUDE_PROJ_PREFIX}${baseSlug}`,
      slug: baseSlug,
      filePath,
      cwd: effectiveCwd || cwd,
      rawCwd: cwd,
      title: resolvedTitle,
      summary: firstPrompt ? firstPrompt.replace(/\s+/g, " ").slice(0, 140) : resolvedTitle,
      isStarred: Boolean(desktopRec?.isStarred),
      isArchived: Boolean(desktopRec?.isArchived),
      createTime: firstTs || new Date(stat.birthtimeMs || stat.mtimeMs).toISOString(),
      updateTime: new Date(updateMs).toISOString(),
      mtimeMs: updateMs,
    };

    this.sessionMetaCache.set(filePath, {
      mtimeMs: stat.mtimeMs,
      size: stat.size,
      desktopTitle: desktopRec?.title || "",
      meta,
    });
    return meta;
  }

  _scanProjectDirs() {
    const { extraFolders } = this._loadDesktopMetadata();
    const byBaseSlug = new Map(); // baseSlug -> { id, slug, name, folders, files[], latestMtimeMs }
    const folderKeyToBaseSlug = new Map();
    const homeNorm = path.resolve(os.homedir()).toLowerCase();

    if (fs.existsSync(this.projectsRoot)) {
      let entries = [];
      try {
        entries = fs.readdirSync(this.projectsRoot, { withFileTypes: true });
      } catch {
        entries = [];
      }

      for (const entry of entries) {
        if (!entry.isDirectory()) continue;
        const rawSlug = entry.name;
        if (EPHEMERAL_SLUG_RE.test(rawSlug)) continue;
        if (!/^[A-Za-z0-9_-]+$/.test(rawSlug)) continue;

        const baseSlug = normalizeBaseSlug(rawSlug);
        const dirPath = path.join(this.projectsRoot, rawSlug);
        let files = [];
        try {
          files = fs
            .readdirSync(dirPath)
            .filter((f) => f.endsWith(".jsonl"))
            .map((f) => {
              const fp = path.join(dirPath, f);
              const st = fs.statSync(fp);
              return { name: f, fullPath: fp, stat: st };
            })
            .filter((f) => f.stat.size > 0);
        } catch {
          continue;
        }
        if (files.length === 0) continue;

        let group = byBaseSlug.get(baseSlug);
        if (!group) {
          group = {
            id: `${CLAUDE_PROJ_PREFIX}${baseSlug}`,
            slug: baseSlug,
            name: "",
            folders: [],
            latestMtimeMs: 0,
            files: [],
          };
          byBaseSlug.set(baseSlug, group);
        }
        group.files.push(...files);
      }
    }

    // Finalize JSONL-backed project groups
    for (const [baseSlug, group] of [...byBaseSlug.entries()]) {
      group.files.sort((a, b) => b.stat.mtimeMs - a.stat.mtimeMs);
      let resolvedCwd = "";
      for (const f of group.files.slice(0, 5)) {
        const s = this._extractSessionSummary(f.fullPath, f.stat, baseSlug);
        if (s.mtimeMs > group.latestMtimeMs) {
          group.latestMtimeMs = s.mtimeMs;
        }
        if (!resolvedCwd && s.cwd) {
          resolvedCwd = s.cwd;
        }
      }
      if (!group.latestMtimeMs && group.files[0]) {
        group.latestMtimeMs = group.files[0].stat.mtimeMs;
      }

      if (resolvedCwd && path.resolve(resolvedCwd).toLowerCase() === homeNorm) {
        byBaseSlug.delete(baseSlug);
        continue;
      }

      const displayName = resolvedCwd
        ? crossPlatformBasename(resolvedCwd)
        : baseSlug.replace(/^[A-Za-z]--/, "").replace(/^Tools-/i, "");

      group.name = displayName;
      group.folders = resolvedCwd ? [resolvedCwd] : [];
      if (resolvedCwd) {
        folderKeyToBaseSlug.set(resolvedCwd.replace(/[\\/]+$/, "").toLowerCase(), baseSlug);
      }
    }

    // Merge extra Claude Desktop project folders (from remote-session-spaces / claude-code-sessions / git-worktrees)
    for (const [lowerFolder, info] of extraFolders.entries()) {
      if (folderKeyToBaseSlug.has(lowerFolder)) {
        const existing = byBaseSlug.get(folderKeyToBaseSlug.get(lowerFolder));
        if (existing && info.lastSeenMs > existing.latestMtimeMs) {
          existing.latestMtimeMs = info.lastSeenMs;
        }
        continue;
      }
      const slug = normalizeBaseSlug(folderToSlug(info.folder));
      if (!slug || EPHEMERAL_SLUG_RE.test(slug)) continue;
      if (byBaseSlug.has(slug)) {
        const existing = byBaseSlug.get(slug);
        if (existing.folders.length === 0) {
          existing.folders = [info.folder];
          existing.name = crossPlatformBasename(info.folder);
        }
        if (info.lastSeenMs > existing.latestMtimeMs) {
          existing.latestMtimeMs = info.lastSeenMs;
        }
        continue;
      }
      byBaseSlug.set(slug, {
        id: `${CLAUDE_PROJ_PREFIX}${slug}`,
        slug,
        name: crossPlatformBasename(info.folder),
        folders: [info.folder],
        latestMtimeMs: info.lastSeenMs,
        files: [],
      });
      folderKeyToBaseSlug.set(lowerFolder, slug);
    }

    const groups = [...byBaseSlug.values()];
    groups.sort((a, b) => {
      if (b.latestMtimeMs !== a.latestMtimeMs) return b.latestMtimeMs - a.latestMtimeMs;
      return a.name.localeCompare(b.name, undefined, { sensitivity: "base" });
    });
    return groups;
  }

  listProjects() {
    const groups = this._scanProjectDirs();
    const nameCounts = new Map();
    for (const g of groups) {
      const k = g.name.toLowerCase();
      nameCounts.set(k, (nameCounts.get(k) || 0) + 1);
    }
    return groups.map((g) => {
      let displayName = g.name;
      if ((nameCounts.get(g.name.toLowerCase()) || 0) > 1 && g.folders[0]) {
        const parts = g.folders[0].replace(/\\/g, "/").replace(/\/+$/, "").split("/").filter(Boolean);
        const parent = parts.length >= 2 ? parts[parts.length - 2] : "";
        if (parent) {
          displayName = `${g.name} (${parent})`;
        }
      }
      return {
        id: g.id,
        name: displayName,
        folders: g.folders,
        agentId: "claude-code",
        isSidecar: false,
        sidecarId: null,
      };
    });
  }

  _buildConversationObject(summary) {
    const ann = this.annotationsByConv.get(summary.convId) || {};
    const isRunning = this.activeRuns.has(summary.convId);
    const archived =
      ann.archived !== undefined ? Boolean(ann.archived) : Boolean(summary.isArchived);
    const starred =
      ann.starred !== undefined ? Boolean(ann.starred) : Boolean(summary.isStarred);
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
        starred,
        archived,
        tags: Array.isArray(ann.tags) ? ann.tags : [],
      },
      state: {
        summary: summary.summary || summary.title,
        runState: isRunning ? "RUN_STATE_RUNNING" : "RUN_STATE_IDLE",
        updateTime: isRunning ? new Date().toISOString() : summary.updateTime,
      },
    };
  }

  listConversations({ projectId, includeArchived = false, limitPerProject = 15 } = {}) {
    const groups = this._scanProjectDirs();
    const out = [];
    const seenConvIds = new Set();

    for (const g of groups) {
      if (projectId && g.id !== projectId) continue;
      for (const f of g.files.slice(0, limitPerProject)) {
        const summary = this._extractSessionSummary(f.fullPath, f.stat, g.slug);
        if (seenConvIds.has(summary.convId)) continue;
        seenConvIds.add(summary.convId);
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
          slug: normalizeBaseSlug(entry.name),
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
    const candidateCwd =
      (summary.rawCwd && fs.existsSync(summary.rawCwd) && summary.rawCwd) ||
      (summary.cwd && fs.existsSync(summary.cwd) && summary.cwd) ||
      process.cwd();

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
        cwd: candidateCwd,
        stdio: ["ignore", "pipe", "pipe"],
        windowsVerbatimArguments: true,
        windowsHide: true,
      });
    } else {
      proc = spawn(claudeBin, cliArgs, {
        cwd: candidateCwd,
        stdio: ["ignore", "pipe", "pipe"],
        windowsHide: true,
      });
    }

    this.activeRuns.set(conversationId, proc);
    this.logBuffer?.push(
      "INFO",
      `Resumed Claude session ${loc.sessionId} in ${candidateCwd}`
    );

    let stderrText = "";
    proc.stderr?.on("data", (chunk) => {
      stderrText += chunk.toString();
    });
    proc.stdout?.on("data", () => {});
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

  cancelRun(convId) {
    const proc = this.activeRuns.get(convId);
    if (!proc) {
      return { ok: true, cancelled: false };
    }
    this.activeRuns.delete(convId);
    if (process.platform === "win32" && proc.pid) {
      try {
        spawn("taskkill", ["/PID", String(proc.pid), "/T", "/F"], {
          windowsHide: true,
          stdio: "ignore",
        });
      } catch {
        // fall through to proc.kill
      }
      try {
        proc.kill();
      } catch {
        // ignore
      }
    } else {
      try {
        proc.kill("SIGTERM");
      } catch {
        // ignore
      }
    }
    this.logBuffer?.push("INFO", `Cancelled Claude run for ${convId}`);
    return { ok: true, cancelled: true };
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
