import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { spawn } from "node:child_process";
import readline from "node:readline";

function findExecutableInPath(names) {
  const pathEnv = process.env.PATH || "";
  const dirs = pathEnv.split(path.delimiter).filter(Boolean);
  const exts =
    process.platform === "win32"
      ? (process.env.PATHEXT || ".COM;.EXE;.BAT;.CMD").split(";").filter(Boolean)
      : [""];

  for (const name of names) {
    for (const dir of dirs) {
      for (const ext of exts) {
        const candidate = path.join(dir, name.endsWith(ext) ? name : name + ext);
        try {
          const stat = fs.statSync(candidate);
          if (stat.isFile()) return candidate;
        } catch {
          // continue
        }
      }
    }
  }
  return null;
}

export const STANDARD_AGENT_CATALOG = [
  {
    id: "antigravity-desktop",
    name: "Antigravity Desktop",
    protocolType: "antigravity-ls",
    description: "Sync live chats with the running Antigravity Desktop App.",
    detectNames: [],
    command: null,
    args: [],
    npxArgs: null,
  },
  {
    id: "antigravity-cli",
    name: "Antigravity CLI",
    protocolType: "acp",
    description: "Google Antigravity CLI over Agent Client Protocol (agy acp).",
    detectNames: ["agy"],
    command: "agy",
    args: ["acp"],
    npxArgs: null,
  },
  {
    id: "claude-code",
    name: "Claude Code",
    protocolType: "acp",
    description: "Anthropic Claude Desktop & Claude Code via @agentclientprotocol/claude-agent-acp.",
    detectNames: ["claude-agent-acp", "claude"],
    command: "claude-agent-acp",
    args: [],
    npxArgs: ["-y", "@agentclientprotocol/claude-agent-acp"],
  },
  {
    id: "grok-bot",
    name: "Grok Bot",
    protocolType: "grokbot",
    description: "xAI Grok Bot Desktop via grokbot local bridge.",
    detectNames: ["grokbot"],
    command: "grokbot",
    args: [],
    npxArgs: null,
  },
  {
    id: "github-copilot",
    name: "GitHub Copilot",
    protocolType: "acp",
    description: "GitHub Copilot CLI over Agent Client Protocol (copilot --acp).",
    detectNames: ["copilot"],
    command: "copilot",
    args: ["--acp", "--stdio"],
    npxArgs: ["-y", "@github/copilot", "--acp", "--stdio"],
  },
  {
    id: "codex",
    name: "Codex",
    protocolType: "acp",
    description: "OpenAI Codex via @zed-industries/codex-acp.",
    detectNames: ["codex-acp", "codex"],
    command: "codex-acp",
    args: [],
    npxArgs: ["-y", "@zed-industries/codex-acp"],
  },
  {
    id: "gemini-cli",
    name: "Gemini CLI",
    protocolType: "acp",
    description: "Google Gemini CLI via --acp JSON-RPC stdio.",
    detectNames: ["gemini"],
    command: "gemini",
    args: ["--acp"],
    npxArgs: ["-y", "@google/gemini-cli", "--acp"],
  },
  {
    id: "opencode",
    name: "OpenCode",
    protocolType: "acp",
    description: "OpenCode agent via opencode-ai acp.",
    detectNames: ["opencode"],
    command: "opencode",
    args: ["acp"],
    npxArgs: ["-y", "opencode-ai", "acp"],
  },
];

export async function detectAgents({ lsClient, customAgents = [] } = {}) {
  const hasNpx = Boolean(findExecutableInPath(["npx"]));
  let lsConnected = false;
  if (lsClient) {
    try {
      await lsClient.discover();
      lsConnected = true;
    } catch {
      lsConnected = false;
    }
  }

  const agents = [];
  for (const spec of STANDARD_AGENT_CATALOG) {
    if (spec.id === "antigravity-desktop") {
      agents.push({
        id: spec.id,
        name: spec.name,
        protocolType: spec.protocolType,
        installed: lsConnected,
        availableViaNpx: false,
        description: spec.description,
      });
      continue;
    }
    const found = findExecutableInPath(spec.detectNames);
    agents.push({
      id: spec.id,
      name: spec.name,
      protocolType: spec.protocolType,
      installed: Boolean(found),
      availableViaNpx: Boolean(spec.npxArgs && hasNpx),
      description: spec.description,
    });
  }

  for (const custom of customAgents) {
    agents.push({
      id: custom.id,
      name: custom.name || custom.id,
      protocolType: "acp",
      installed: true,
      availableViaNpx: false,
      description: custom.description || "Custom ACP agent adapter",
    });
  }

  const defaultAgent =
    agents.find((a) => a.id === "antigravity-desktop" && a.installed) ||
    agents.find((a) => a.installed) ||
    agents.find((a) => a.availableViaNpx) ||
    agents[0];

  return {
    agents,
    defaultAgentId: defaultAgent?.id || "antigravity-desktop",
  };
}

function resolveLaunchSpec(agentId, customAgents = []) {
  const custom = customAgents.find((a) => a.id === agentId);
  if (custom) {
    return { command: custom.command, args: custom.args || [] };
  }
  const spec = STANDARD_AGENT_CATALOG.find((a) => a.id === agentId && a.protocolType === "acp");
  if (!spec) {
    throw new Error(`Unsupported ACP agent: ${agentId}`);
  }
  const directBin = findExecutableInPath([spec.command]);
  if (directBin) {
    return { command: directBin, args: spec.args };
  }
  if (spec.npxArgs) {
    const bundledNpxCli = path.join(
      path.dirname(process.execPath),
      "node_modules",
      "npm",
      "bin",
      "npx-cli.js"
    );
    if (fs.existsSync(bundledNpxCli)) {
      return { command: process.execPath, args: [bundledNpxCli, ...spec.npxArgs] };
    }
    const npxBin = findExecutableInPath(["npx"]);
    if (npxBin) {
      return { command: npxBin, args: spec.npxArgs };
    }
  }
  throw new Error(`Agent '${spec.name}' is not installed on this computer.`);
}

function safeResolveWithin(rootDir, targetPath) {
  const resolvedRoot = fs.realpathSync(rootDir);
  const candidate = path.isAbsolute(targetPath)
    ? path.resolve(targetPath)
    : path.resolve(resolvedRoot, targetPath);
  const rel = path.relative(resolvedRoot, candidate);
  if (rel.startsWith("..") || path.isAbsolute(rel)) {
    throw new Error("Path outside session workspace is forbidden");
  }
  return candidate;
}

function quoteWinCmdArg(arg) {
  const s = String(arg);
  if (!/[\s"&|<>^()]/.test(s)) return s;
  return `"${s.replace(/"/g, '""')}"`;
}

class AcpProcessClient {
  constructor({ command, args, cwd, onUpdate, onExit }) {
    this.command = command;
    this.args = args;
    this.cwd = cwd;
    this.onUpdate = onUpdate;
    this.onExit = onExit;
    this.proc = null;
    this.nextRpcId = 1;
    this.pending = new Map();
    this.remoteSessionId = null;
    this.exited = false;
  }

  async start() {
    const isWinBatch = process.platform === "win32" && /\.(cmd|bat)$/i.test(this.command);
    if (isWinBatch) {
      const comspec = process.env.ComSpec || "cmd.exe";
      const cmdLine = `"${quoteWinCmdArg(this.command)}${
        this.args.length ? " " + this.args.map(quoteWinCmdArg).join(" ") : ""
      }"`;
      this.proc = spawn(comspec, ["/d", "/s", "/c", cmdLine], {
        cwd: this.cwd,
        stdio: ["pipe", "pipe", "pipe"],
        windowsVerbatimArguments: true,
        windowsHide: true,
      });
    } else {
      this.proc = spawn(this.command, this.args, {
        cwd: this.cwd,
        stdio: ["pipe", "pipe", "pipe"],
        windowsHide: true,
      });
    }

    const rl = readline.createInterface({ input: this.proc.stdout });
    rl.on("line", (line) => {
      const trimmed = line.trim();
      if (!trimmed) return;
      let msg;
      try {
        msg = JSON.parse(trimmed);
      } catch {
        return;
      }
      this._handleIncoming(msg);
    });

    this.proc.on("error", (err) => {
      this._rejectAllPending(err);
    });

    this.proc.on("close", (code) => {
      this.exited = true;
      this._rejectAllPending(new Error(`ACP process exited with code ${code}`));
      this.onExit?.(code);
    });

    await this.request("initialize", {
      protocolVersion: 1,
      clientCapabilities: {
        fs: { readTextFile: true, writeTextFile: true },
      },
      clientInfo: { name: "sauma-bridge", version: "1.2.0" },
    });

    const sessionRes = await this.request("session/new", {
      cwd: this.cwd,
      mcpServers: [],
    });
    this.remoteSessionId = sessionRes?.sessionId || "default";
    return this.remoteSessionId;
  }

  _sendRaw(obj) {
    if (!this.proc || this.exited || !this.proc.stdin.writable) {
      throw new Error("ACP process stdin is not writable");
    }
    this.proc.stdin.write(JSON.stringify(obj) + "\n", "utf8");
  }

  request(method, params = {}, timeoutMs = 120000) {
    const id = this.nextRpcId++;
    return new Promise((resolve, reject) => {
      const makeTimer = () =>
        setTimeout(() => {
          if (this.pending.has(id)) {
            this.pending.delete(id);
            reject(new Error(`ACP request timeout: ${method}`));
          }
        }, timeoutMs);
      const timer = makeTimer();
      this.pending.set(id, { resolve, reject, timer, timeoutMs, method });
      try {
        this._sendRaw({ jsonrpc: "2.0", id, method, params });
      } catch (err) {
        clearTimeout(timer);
        this.pending.delete(id);
        reject(err);
      }
    });
  }

  _touchPendingTimers() {
    for (const [id, waiter] of this.pending.entries()) {
      clearTimeout(waiter.timer);
      waiter.timer = setTimeout(() => {
        if (this.pending.has(id)) {
          this.pending.delete(id);
          waiter.reject(new Error(`ACP request timeout: ${waiter.method}`));
        }
      }, waiter.timeoutMs || 120000);
    }
  }

  _handleIncoming(msg) {
    // Response to our request
    if (msg.id !== undefined && msg.method === undefined) {
      const waiter = this.pending.get(msg.id);
      if (!waiter) return;
      this.pending.delete(msg.id);
      clearTimeout(waiter.timer);
      if (msg.error) {
        waiter.reject(new Error(msg.error.message || JSON.stringify(msg.error)));
      } else {
        waiter.resolve(msg.result);
      }
      return;
    }

    // Notification
    if (msg.id === undefined && msg.method === "session/update") {
      this._touchPendingTimers();
      this.onUpdate?.(msg.params?.update || msg.params || {});
      return;
    }

    // Incoming request from agent
    if (msg.id !== undefined && msg.method) {
      this._handleAgentRequest(msg);
    }
  }

  _handleAgentRequest(msg) {
    try {
      if (msg.method === "session/request_permission") {
        const options = Array.isArray(msg.params?.options) ? msg.params.options : [];
        const allowOpt =
          options.find((o) => String(o.kind || "").includes("allow_once")) ||
          options.find((o) => String(o.kind || "").includes("allow")) ||
          options[0];
        this._sendRaw({
          jsonrpc: "2.0",
          id: msg.id,
          result: {
            outcome: allowOpt
              ? { outcome: "selected", optionId: allowOpt.optionId }
              : { outcome: "cancelled" },
          },
        });
        return;
      }
      if (msg.method === "fs/read_text_file") {
        const full = safeResolveWithin(this.cwd, msg.params?.path || "");
        const content = fs.readFileSync(full, "utf8");
        this._sendRaw({ jsonrpc: "2.0", id: msg.id, result: { content } });
        return;
      }
      if (msg.method === "fs/write_text_file") {
        const full = safeResolveWithin(this.cwd, msg.params?.path || "");
        fs.mkdirSync(path.dirname(full), { recursive: true });
        fs.writeFileSync(full, String(msg.params?.content || ""), "utf8");
        this._sendRaw({ jsonrpc: "2.0", id: msg.id, result: {} });
        return;
      }
      this._sendRaw({
        jsonrpc: "2.0",
        id: msg.id,
        error: { code: -32601, message: `Method not implemented: ${msg.method}` },
      });
    } catch (err) {
      this._sendRaw({
        jsonrpc: "2.0",
        id: msg.id,
        error: { code: -32000, message: err.message },
      });
    }
  }

  _rejectAllPending(err) {
    for (const waiter of this.pending.values()) {
      clearTimeout(waiter.timer);
      waiter.reject(err);
    }
    this.pending.clear();
  }

  dispose() {
    this.exited = true;
    this._rejectAllPending(new Error("ACP session closed"));
    if (this.proc && !this.proc.killed) {
      try {
        this.proc.kill();
      } catch {
        // Ignore
      }
    }
    this.proc = null;
  }
}

export class AcpManager {
  constructor({ syncDb, customAgents = [], logBuffer = null }) {
    this.syncDb = syncDb;
    this.customAgents = customAgents;
    this.logBuffer = logBuffer;
    this.clients = new Map();
    this.activeTurns = new Map();
  }

  static isAcpSessionId(id) {
    return typeof id === "string" && id.startsWith("acp_");
  }

  async createSession({ agentId, projectId = null, cwd = process.cwd(), title = "", model = null, promptText = "" }) {
    const id = `acp_${crypto.randomUUID().replace(/-/g, "").slice(0, 16)}`;
    const safeTitle =
      title && String(title).trim()
        ? String(title).trim()
        : promptText
        ? String(promptText).trim().slice(0, 60)
        : `New ${agentId} chat`;
    const safeCwd = cwd && fs.existsSync(cwd) ? cwd : process.cwd();

    const conversation = this.syncDb.createSession({
      id,
      agentId,
      projectId,
      cwd: safeCwd,
      title: safeTitle,
      model,
      summary: promptText ? String(promptText).slice(0, 120) : "",
      runState: promptText ? "RUN_STATE_RUNNING" : "RUN_STATE_IDLE",
    });

    if (promptText && String(promptText).trim()) {
      // Kick off prompt asynchronously so HTTP 201 returns right away and client streams deltas.
      void this.sendMessage({ conversationId: id, promptText, model });
    }
    return conversation;
  }

  async _ensureClient(sessionRow) {
    const existing = this.clients.get(sessionRow.id);
    if (existing && !existing.exited) {
      return existing;
    }
    const { command, args } = resolveLaunchSpec(sessionRow.agent_id, this.customAgents);
    const client = new AcpProcessClient({
      command,
      args,
      cwd: sessionRow.cwd || process.cwd(),
      onUpdate: (update) => this._handleSessionUpdate(sessionRow.id, update),
      onExit: () => {
        this.clients.delete(sessionRow.id);
        const turn = this.activeTurns.get(sessionRow.id);
        if (turn) {
          turn.isComplete = true;
          this.syncDb.upsertMessage(sessionRow.id, turn);
          this.activeTurns.delete(sessionRow.id);
        }
        this.syncDb.setSessionRunState(sessionRow.id, "RUN_STATE_IDLE");
      },
    });
    this.clients.set(sessionRow.id, client);
    try {
      await client.start();
    } catch (err) {
      this.clients.delete(sessionRow.id);
      client.dispose();
      throw err;
    }
    return client;
  }

  _handleSessionUpdate(sessionId, update) {
    const turn = this.activeTurns.get(sessionId);
    if (!turn || !update) return;
    const kind = update.sessionUpdate || update.type || "";

    if (kind === "agent_message_chunk") {
      const chunkText = update.content?.text || update.text || "";
      if (chunkText) {
        turn.text += chunkText;
        this.syncDb.upsertMessage(sessionId, turn);
      }
      return;
    }

    if (kind === "agent_thought_chunk") {
      const chunkText = update.content?.text || update.text || "";
      if (chunkText) {
        turn.thinking = (turn.thinking || "") + chunkText;
        this.syncDb.upsertMessage(sessionId, turn);
      }
      return;
    }

    if (kind === "tool_call" || kind === "tool_call_update") {
      const tcId = String(update.toolCallId || update.id || `tc_${turn.toolCalls.length + 1}`);
      const name = String(update.title || update.name || update.kind || "tool");
      const summary = String(update.status || update.summary || "");
      const idx = turn.toolCalls.findIndex((t) => t.id === tcId);
      if (idx >= 0) {
        turn.toolCalls[idx] = {
          id: tcId,
          name: name || turn.toolCalls[idx].name,
          summary: summary || turn.toolCalls[idx].summary,
        };
      } else {
        turn.toolCalls.push({ id: tcId, name, summary });
      }
      this.syncDb.upsertMessage(sessionId, turn);
    }
  }

  async sendMessage({ conversationId, promptText, model = null }) {
    const row = this.syncDb.getSessionRow(conversationId);
    if (!row) {
      const err = new Error(`ACP session not found: ${conversationId}`);
      err.statusCode = 404;
      throw err;
    }

    const existingMsgs = this.syncDb.getMessages(conversationId);
    const nextStep = existingMsgs.length;

    const userMsg = {
      id: `${conversationId}_u_${nextStep}`,
      stepIndex: nextStep,
      role: "user",
      text: String(promptText || ""),
      attachments: [],
      toolCalls: [],
      isComplete: true,
      createdAt: new Date().toISOString(),
    };
    this.syncDb.upsertMessage(conversationId, userMsg);

    const assistantMsg = {
      id: `${conversationId}_a_${nextStep + 1}`,
      stepIndex: nextStep + 1,
      role: "assistant",
      text: "",
      thinking: "",
      attachments: [],
      toolCalls: [],
      model: model || row.agent_id,
      isComplete: false,
      createdAt: new Date().toISOString(),
    };
    this.activeTurns.set(conversationId, assistantMsg);
    this.syncDb.setSessionRunState(
      conversationId,
      "RUN_STATE_RUNNING",
      String(promptText || "").slice(0, 120)
    );
    this.syncDb.upsertMessage(conversationId, assistantMsg);

    try {
      const client = await this._ensureClient(row);
      await client.request(
        "session/prompt",
        {
          sessionId: client.remoteSessionId,
          prompt: [{ type: "text", text: String(promptText || "") }],
        },
        600000
      );
      assistantMsg.isComplete = true;
      this.syncDb.upsertMessage(conversationId, assistantMsg);
      this.syncDb.setSessionRunState(
        conversationId,
        "RUN_STATE_IDLE",
        (assistantMsg.text || row.summary || "").slice(0, 120)
      );
    } catch (err) {
      this.logBuffer?.push("ERROR", `ACP [${row.agent_id}] error: ${err.message}`);
      assistantMsg.text =
        assistantMsg.text || `Could not complete prompt with ${row.agent_id}: ${err.message}`;
      assistantMsg.isComplete = true;
      this.syncDb.upsertMessage(conversationId, assistantMsg);
      this.syncDb.setSessionRunState(conversationId, "RUN_STATE_IDLE");
    } finally {
      this.activeTurns.delete(conversationId);
    }
    return { ok: true };
  }

  cancelTurn(conversationId) {
    const client = this.clients.get(conversationId);
    const turn = this.activeTurns.get(conversationId);
    const hadActive = Boolean(client || turn);

    if (client && !client.exited) {
      try {
        client._sendRaw({
          jsonrpc: "2.0",
          method: "session/cancel",
          params: { sessionId: client.remoteSessionId || "default" },
        });
      } catch {
        // Ignore write errors during cancel
      }
      client.dispose();
      this.clients.delete(conversationId);
    }

    if (turn) {
      turn.text = turn.text
        ? `${turn.text}\n\n*(Stopped from Sauma)*`
        : "*(Stopped from Sauma)*";
      turn.isComplete = true;
      this.syncDb.upsertMessage(conversationId, turn);
      this.activeTurns.delete(conversationId);
    }

    this.syncDb.setSessionRunState(conversationId, "RUN_STATE_IDLE");
    this.logBuffer?.push("INFO", `Cancelled ACP turn for ${conversationId}`);
    return { ok: true, cancelled: hadActive };
  }

  deleteSession(conversationId) {
    const client = this.clients.get(conversationId);
    if (client) {
      client.dispose();
      this.clients.delete(conversationId);
    }
    this.activeTurns.delete(conversationId);
    this.syncDb.deleteSession(conversationId);
  }

  shutdown() {
    for (const client of this.clients.values()) {
      client.dispose();
    }
    this.clients.clear();
    this.activeTurns.clear();
  }
}
