import http from "node:http";
import fs from "node:fs";
import crypto from "node:crypto";
import path from "node:path";
import { getLanAddresses } from "./config.mjs";
import { getCachedTailscaleStatus, buildPairingHosts } from "./tailscale.mjs";
import { PairingManager } from "./pairing.mjs";
import { renderQrTerminal, renderQrPng } from "./qr.mjs";
import { SaumaSyncDB } from "./syncDb.mjs";
import { AcpManager, detectAgents } from "./acpAdapter.mjs";
import { ClaudeStore } from "./claudeStore.mjs";
import { GrokbotStore } from "./grokbotStore.mjs";
import { LogRingBuffer, CommandHistory, getSystemTelemetry } from "./diagnostics.mjs";
import {
  resolveProjectFolder,
  listProjectFiles,
  readProjectFile,
  getProjectGitDiff,
  execProjectCommand,
} from "./workspaceTools.mjs";
import {
  parseTranscript,
  getTranscriptFingerprint,
  listArtifacts,
  getArtifactFile,
} from "./transcriptParser.mjs";

const MAX_UPLOAD_BYTES = 50 * 1024 * 1024; // 50 MB
const MAX_JSON_BYTES = 70 * 1024 * 1024; // Allows ~50 MB base64 payload

function setCorsHeaders(res) {
  res.setHeader("Access-Control-Allow-Origin", "*");
  res.setHeader(
    "Access-Control-Allow-Headers",
    "Content-Type, Authorization, X-Filename, X-Conversation-Id"
  );
  res.setHeader(
    "Access-Control-Allow-Methods",
    "GET, POST, PATCH, PUT, DELETE, OPTIONS"
  );
}

function sendJson(res, statusCode, payload) {
  const body = JSON.stringify(payload);
  res.statusCode = statusCode;
  res.setHeader("Content-Type", "application/json; charset=utf-8");
  res.setHeader("Content-Length", Buffer.byteLength(body));
  res.end(body);
}

function readBuffer(req, maxBytes) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    let aborted = false;

    req.on("data", (chunk) => {
      if (aborted) return;
      total += chunk.length;
      if (total > maxBytes) {
        aborted = true;
        const err = new Error(`Payload exceeds ${Math.round(maxBytes / (1024 * 1024))} MB limit`);
        err.statusCode = 413;
        reject(err);
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => {
      if (!aborted) resolve(Buffer.concat(chunks));
    });
    req.on("error", (err) => {
      if (!aborted) reject(err);
    });
  });
}

async function readJsonBody(req) {
  const buf = await readBuffer(req, MAX_JSON_BYTES);
  if (buf.length === 0) return {};
  try {
    return JSON.parse(buf.toString("utf8"));
  } catch {
    const err = new Error("Invalid JSON request body");
    err.statusCode = 400;
    throw err;
  }
}

function timingSafeTokenMatch(expected, candidate) {
  if (!expected || !candidate) return false;
  const a = Buffer.from(String(expected));
  const b = Buffer.from(String(candidate));
  if (a.length !== b.length) return false;
  return crypto.timingSafeEqual(a, b);
}

function extractToken(req, url) {
  const auth = req.headers.authorization || "";
  if (auth.toLowerCase().startsWith("bearer ")) {
    return auth.slice(7).trim();
  }
  const qToken = url.searchParams.get("token");
  if (qToken) return qToken.trim();
  return "";
}

function isLoopbackRequest(req) {
  const remote = req.socket?.remoteAddress || "";
  return remote === "127.0.0.1" || remote === "::1" || remote === "::ffff:127.0.0.1";
}

function escapeHtml(str) {
  return String(str ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

function writeSseEvent(res, eventName, data) {
  res.write(`event: ${eventName}\ndata: ${JSON.stringify(data)}\n\n`);
}

function tagLsConversation(conv) {
  if (!conv) return conv;
  return {
    ...conv,
    metadata: {
      ...(conv.metadata || {}),
      agentId: conv.metadata?.agentId || "antigravity-desktop",
    },
  };
}

function sortConversationsByUpdated(list) {
  return list.sort((a, b) => {
    const ta = a?.state?.updateTime || a?.metadata?.createTime || "";
    const tb = b?.state?.updateTime || b?.metadata?.createTime || "";
    return tb.localeCompare(ta);
  });
}

export function createBridgeServer({
  config,
  lsClient,
  attachmentStore,
  brainRoot,
  pairingManager = new PairingManager(config),
  syncDb = new SaumaSyncDB(config.syncDbPath || ":memory:"),
  customAgents = [],
  acpManager = null,
  claudeStore = null,
  grokbotStore = null,
  logBuffer = new LogRingBuffer(),
  commandHistory = new CommandHistory(),
}) {
  const resolvedAcpManager =
    acpManager || new AcpManager({ syncDb, customAgents, logBuffer });
  const resolvedClaudeStore =
    claudeStore ||
    new ClaudeStore({
      logBuffer,
      annotationsPath: config.dataDir
        ? path.join(config.dataDir, "claude-annotations.json")
        : null,
    });
  const resolvedGrokbotStore = grokbotStore || new GrokbotStore({ logBuffer });
  const resolveLastActivityAt = (convId, conversation) =>
    syncDb.getLastActivityAt(convId) || conversation?.state?.updateTime || null;

  const buildCliAgentWorkspaceProjects = async (baseProjects) => {
    const detected = await detectAgents({ lsClient: null, customAgents });
    const genericCliAgents = detected.agents.filter(
      (a) =>
        a.installed &&
        a.protocolType === "acp" &&
        a.id !== "claude-code" &&
        a.id !== "antigravity-desktop"
    );
    if (genericCliAgents.length === 0) return [];
    const seenFolders = new Set();
    const realWorkspaces = [];
    for (const p of baseProjects) {
      const folder = p.folders?.[0];
      if (!folder) continue;
      const key = folder.replace(/[\\/]+$/, "").toLowerCase();
      if (seenFolders.has(key)) continue;
      seenFolders.add(key);
      realWorkspaces.push({ name: p.name, folder });
    }
    const extra = [];
    for (const agent of genericCliAgents) {
      for (const ws of realWorkspaces) {
        const slug = ws.folder
          .replace(/[\\/]+$/, "")
          .replace(/[^A-Za-z0-9]/g, "-")
          .replace(/^-+|-+$/g, "");
        extra.push({
          id: `acp_proj_${agent.id}_${slug}`,
          name: ws.name,
          folders: [ws.folder],
          agentId: agent.id,
          isSidecar: false,
          sidecarId: null,
        });
      }
    }
    return extra;
  };
  const listAllProjects = async ({ includeSidecars = false } = {}) => {
    const lsProjects = lsClient.listProjects({ includeSidecars });
    const claudeProjects = resolvedClaudeStore.listProjects();
    const grokProjects = await resolvedGrokbotStore.listProjects();
    const cliProjects = await buildCliAgentWorkspaceProjects([
      ...lsProjects,
      ...claudeProjects,
    ]);
    return [...lsProjects, ...claudeProjects, ...grokProjects, ...cliProjects];
  };
  const startedAt = Date.now();
  logBuffer.push("INFO", `Sauma Bridge initialized for ${config.machineName}`);

  const server = http.createServer(async (req, res) => {
    setCorsHeaders(res);

    if (req.method === "OPTIONS") {
      res.statusCode = 204;
      res.end();
      return;
    }

    const url = new URL(req.url || "/", `http://${req.headers.host || "localhost"}`);
    const pathname = url.pathname;
    if (!pathname.endsWith("/stream") && pathname !== "/api/diagnostics") {
      logBuffer.push("INFO", `${req.method} ${pathname}`);
    }

    try {
      // Localhost pairing metadata JSON (loopback only, no authToken)
      if (req.method === "GET" && pathname === "/pair/info") {
        if (!isLoopbackRequest(req)) {
          sendJson(res, 403, {
            error: "Pairing info is only accessible from localhost (127.0.0.1)",
          });
          return;
        }
        const lanAddresses = getLanAddresses();
        const pairingHosts = buildPairingHosts(lanAddresses, getCachedTailscaleStatus());
        const actualPort = server.address()?.port || config.port;
        const pairingUri = pairingManager.buildPairingUri({
          host: pairingHosts.primary,
          port: actualPort,
          alternates: pairingHosts.alternates,
        });
        sendJson(res, 200, {
          ok: true,
          machineName: config.machineName,
          port: actualPort,
          serverFingerprint: config.serverFingerprint,
          pairingUri,
        });
        return;
      }

      // Localhost pairing QR PNG (loopback only)
      if (req.method === "GET" && pathname === "/pair/qr.png") {
        if (!isLoopbackRequest(req)) {
          sendJson(res, 403, {
            error: "Pairing QR is only accessible from localhost (127.0.0.1)",
          });
          return;
        }
        const lanAddresses = getLanAddresses();
        const pairingHosts = buildPairingHosts(lanAddresses, getCachedTailscaleStatus());
        const actualPort = server.address()?.port || config.port;
        const pairingUri = pairingManager.buildPairingUri({
          host: pairingHosts.primary,
          port: actualPort,
          alternates: pairingHosts.alternates,
        });
        const png = renderQrPng(pairingUri, 6, 4);
        res.statusCode = 200;
        res.setHeader("Content-Type", "image/png");
        res.setHeader("Cache-Control", "no-store");
        res.setHeader("Content-Length", png.length);
        res.end(png);
        return;
      }

      // Localhost pairing web page
      if (req.method === "GET" && pathname === "/") {
        if (!isLoopbackRequest(req)) {
          sendJson(res, 200, {
            service: "sauma-bridge",
            ok: true,
            note: "Open http://127.0.0.1:8787 on the host computer to pair a device.",
          });
          return;
        }
        const lanAddresses = getLanAddresses();
        const pairingHosts = buildPairingHosts(lanAddresses, getCachedTailscaleStatus());
        const actualPort = server.address()?.port || config.port;
        const pairingUri = pairingManager.buildPairingUri({
          host: pairingHosts.primary,
          port: actualPort,
          alternates: pairingHosts.alternates,
        });
        const sidecarMode = Boolean(process.env.ANTIGRAVITY_EXECUTABLE_DATA_DIR);
        const modeLabel = sidecarMode
          ? "Antigravity Plugin Sidecar (--as-user)"
          : "Standalone CLI";
        const urlItems = lanAddresses
          .map((addr) => {
            const tag = addr.isTailscale
              ? "Tailscale"
              : addr.isVirtual
              ? "Virtual"
              : "LAN";
            return `<li><code>http://${escapeHtml(addr.address)}:${actualPort}</code> <span class="tag">${tag}</span> <span class="iface">${escapeHtml(addr.interface)}</span></li>`;
          })
          .join("\n") +
          (getCachedTailscaleStatus()?.dnsName && !lanAddresses.some((a) => a.address === getCachedTailscaleStatus().dnsName)
            ? `\n<li><code>http://${escapeHtml(getCachedTailscaleStatus().dnsName)}:${actualPort}</code> <span class="tag">Tailscale</span> <span class="iface">MagicDNS</span></li>`
            : "");
        const html = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <title>Sauma Bridge — Pairing</title>
  <style>
    body{margin:0;padding:32px 16px;background:#141413;color:#f5f4f0;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;display:flex;justify-content:center}
    main{max-width:560px;width:100%;background:#1e1e1c;border:1px solid #30302d;border-radius:16px;padding:28px;box-sizing:border-box}
    h1{margin:0 0 6px;font-size:22px;font-weight:600}
    .sub{margin:0 0 20px;color:#a8a69e;font-size:14px}
    .pill{display:inline-block;padding:4px 10px;border-radius:999px;background:#2a2926;border:1px solid #3e3c37;color:#d97757;font-size:12px;margin-bottom:18px}
    .qr{display:flex;justify-content:center;padding:18px;background:#fff;border-radius:12px;margin:12px 0 20px}
    .qr img{display:block;image-rendering:pixelated}
    ul{margin:8px 0 18px;padding-left:18px;font-size:13px;line-height:1.7}
    .tag{color:#7cc5a2;font-size:12px;margin-left:4px}
    .iface{color:#8c8a82;font-size:12px}
    code{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:12px;background:#141413;padding:2px 6px;border-radius:6px;word-break:break-all}
    .uri{display:block;padding:10px 12px;margin-top:8px;border:1px solid #30302d;border-radius:8px;background:#141413;color:#d8d6ce}
    .meta{font-size:12px;color:#8c8a82;margin-top:18px}
  </style>
</head>
<body>
  <main>
    <h1>Sauma Bridge</h1>
    <p class="sub">Host: <strong>${escapeHtml(config.machineName)}</strong></p>
    <div class="pill">${escapeHtml(modeLabel)}</div>
    <div class="qr"><img src="/pair/qr.png" alt="Sauma Pairing QR" width="240" height="240"></div>
    <p style="margin:0 0 6px;font-size:13px;color:#d8d6ce">Scan this QR code inside the <strong>Sauma</strong> iPhone app to pair:</p>
    <code class="uri">${escapeHtml(pairingUri)}</code>
    <p style="margin:18px 0 4px;font-size:13px;color:#d8d6ce">Reachable addresses:</p>
    <ul>${urlItems || `<li><code>http://127.0.0.1:${actualPort}</code></li>`}</ul>
    <p class="meta">Fingerprint: <code>${escapeHtml(config.serverFingerprint)}</code> · Port ${actualPort} · Localhost-only pairing page</p>
  </main>
</body>
</html>`;
        res.statusCode = 200;
        res.setHeader("Content-Type", "text/html; charset=utf-8");
        res.setHeader("Cache-Control", "no-store");
        res.setHeader("Content-Length", Buffer.byteLength(html));
        res.end(html);
        return;
      }

      // Unauthenticated health/discovery ping
      if (req.method === "GET" && pathname === "/api/ping") {
        sendJson(res, 200, {
          ok: true,
          service: "sauma-bridge",
          version: "1.2.2",
          machineName: config.machineName,
          serverFingerprint: config.serverFingerprint,
          requiresAuth: true,
        });
        return;
      }

      // Unauthenticated short-lived QR pairing code exchange
      if (req.method === "POST" && pathname === "/api/pair/exchange") {
        const body = await readJsonBody(req);
        const result = pairingManager.exchange({
          code: body.code,
          expectedFp: body.expectedFp || body.fp,
          deviceName: body.deviceName,
        });
        logBuffer.push(
          "INFO",
          `Paired device${result.deviceName ? ` '${result.deviceName}'` : ""} via QR code`
        );
        sendJson(res, 200, result);
        return;
      }

      // Auth gate for all other /api/* endpoints
      if (pathname.startsWith("/api/")) {
        const token = extractToken(req, url);
        if (!timingSafeTokenMatch(config.authToken, token)) {
          sendJson(res, 401, { error: "Unauthorized: invalid or missing bearer token" });
          return;
        }
      }

      // GET /api/status
      if (req.method === "GET" && pathname === "/api/status") {
        let lsConnected = false;
        let lsAddress = null;
        let lsVersion = null;
        let lsError = null;
        try {
          const conn = await lsClient.discover();
          lsConnected = true;
          lsAddress = conn.address;
          lsVersion = conn.lsVersion;
        } catch (err) {
          lsError = err.message;
        }
        const projects = await listAllProjects({ includeSidecars: false });
        sendJson(res, 200, {
          ok: true,
          machineName: config.machineName,
          platform: process.platform,
          lsConnected,
          lsAddress,
          lsVersion,
          lsError,
          projectCount: projects.length,
          syncEngine: syncDb.engine,
          sidecarMode: Boolean(process.env.ANTIGRAVITY_EXECUTABLE_DATA_DIR),
          serverFingerprint: config.serverFingerprint,
          serverTime: new Date().toISOString(),
        });
        return;
      }

      // GET /api/agents
      if (req.method === "GET" && pathname === "/api/agents") {
        const detected = await detectAgents({ lsClient, customAgents });
        sendJson(res, 200, detected);
        return;
      }

      // GET /api/pairing
      if (req.method === "GET" && pathname === "/api/pairing") {
        const addr = server.address();
        const port = typeof addr === "object" && addr ? addr.port : config.port;
        const tailscale = getCachedTailscaleStatus();
        const lanUrls = getLanAddresses().map((info) => ({
          ...info,
          url: `http://${info.address}:${port}`,
        }));
        if (tailscale?.dnsName && !lanUrls.some((u) => u.address === tailscale.dnsName)) {
          lanUrls.push({
            interface: "tailscale",
            address: tailscale.dnsName,
            isTailscale: true,
            isVirtual: false,
            url: `http://${tailscale.dnsName}:${port}`,
          });
        }
        const pairingHosts = buildPairingHosts(getLanAddresses(), tailscale);
        const primaryUrl = `http://${pairingHosts.primary}:${port}`;
        const activeCode = pairingManager.getActiveCode();
        const pairingUri = pairingManager.buildPairingUri({
          host: pairingHosts.primary,
          port,
          alternates: pairingHosts.alternates,
        });
        const directPairingUri = pairingManager.buildDirectPairingUri({ url: primaryUrl });
        sendJson(res, 200, {
          machineName: config.machineName,
          port,
          lanUrls,
          authToken: config.authToken,
          serverFingerprint: config.serverFingerprint,
          pairingCode: activeCode.code,
          pairingExpiresAt: activeCode.expiresAt,
          pairingUri,
          directPairingUri,
          qrTerminal: renderQrTerminal(pairingUri),
        });
        return;
      }

      // GET /api/instances
      if (req.method === "GET" && pathname === "/api/instances") {
        let instances = [];
        try {
          instances = await lsClient.listInstances();
        } catch {
          instances = [];
        }
        sendJson(res, 200, { instances });
        return;
      }

      // POST /api/instances/select
      if (req.method === "POST" && pathname === "/api/instances/select") {
        const body = await readJsonBody(req);
        const instance = await lsClient.selectInstance({
          httpPort: body.httpPort,
          address: body.address,
        });
        logBuffer.push("INFO", `Switched active LS instance to ${instance.address} (v${instance.lsVersion})`);
        sendJson(res, 200, { instance });
        return;
      }

      // GET /api/host-settings
      if (req.method === "GET" && pathname === "/api/host-settings") {
        let instances = [];
        try {
          instances = await lsClient.listInstances();
        } catch {
          instances = [];
        }
        const activeInstance = instances.find((i) => i.isActive) || instances[0] || null;
        const projects = await listAllProjects({ includeSidecars: false });
        sendJson(res, 200, {
          machineName: config.machineName,
          platform: process.platform,
          bridgeVersion: "1.2.2",
          serverFingerprint: config.serverFingerprint,
          activeInstance,
          instances,
          projects,
          supportedModels: [
            "default",
            "gemini-4-carbon",
            "gemini-4-neon",
            "gemini-4-hydrogen",
            "orchestrator",
            "pro",
            "flash",
            "flash_lite",
          ],
          syncedAt: new Date().toISOString(),
        });
        return;
      }

      // GET /api/diagnostics
      if (req.method === "GET" && pathname === "/api/diagnostics") {
        let lsInfo = null;
        try {
          lsInfo = await lsClient.discover();
        } catch {
          lsInfo = null;
        }
        const projects = await listAllProjects({ includeSidecars: false });
        const system = getSystemTelemetry({
          config,
          lsInfo,
          projectCount: projects.length,
          startedAt,
        });
        sendJson(res, 200, {
          system,
          logs: logBuffer.list(),
          commands: commandHistory.list(),
        });
        return;
      }

      // GET /api/projects
      if (req.method === "GET" && pathname === "/api/projects") {
        const includeSidecars = url.searchParams.get("includeSidecars") === "true";
        const agentId = url.searchParams.get("agentId") || "";
        let projects = await listAllProjects({ includeSidecars });
        if (agentId) {
          projects = projects.filter((p) => !p.agentId || p.agentId === agentId);
        }
        sendJson(res, 200, { projects });
        return;
      }

      // GET /api/projects/:id/files
      const projFilesMatch = pathname.match(/^\/api\/projects\/([A-Za-z0-9_-]+)\/files$/);
      if (req.method === "GET" && projFilesMatch) {
        const folderIndex = url.searchParams.get("folderIndex") || "0";
        const relPath = url.searchParams.get("path") || "";
        const rootReal = resolveProjectFolder(
          lsClient,
          projFilesMatch[1],
          folderIndex,
          await listAllProjects({ includeSidecars: false })
        );
        sendJson(res, 200, listProjectFiles(rootReal, relPath));
        return;
      }

      // GET /api/projects/:id/file
      const projFileMatch = pathname.match(/^\/api\/projects\/([A-Za-z0-9_-]+)\/file$/);
      if (req.method === "GET" && projFileMatch) {
        const folderIndex = url.searchParams.get("folderIndex") || "0";
        const relPath = url.searchParams.get("path") || "";
        const rootReal = resolveProjectFolder(
          lsClient,
          projFileMatch[1],
          folderIndex,
          await listAllProjects({ includeSidecars: false })
        );
        sendJson(res, 200, readProjectFile(rootReal, relPath));
        return;
      }

      // GET /api/projects/:id/diff
      const projDiffMatch = pathname.match(/^\/api\/projects\/([A-Za-z0-9_-]+)\/diff$/);
      if (req.method === "GET" && projDiffMatch) {
        const folderIndex = url.searchParams.get("folderIndex") || "0";
        const rootReal = resolveProjectFolder(
          lsClient,
          projDiffMatch[1],
          folderIndex,
          await listAllProjects({ includeSidecars: false })
        );
        const diff = await getProjectGitDiff(rootReal);
        sendJson(res, 200, diff);
        return;
      }

      // POST /api/projects/:id/exec
      const projExecMatch = pathname.match(/^\/api\/projects\/([A-Za-z0-9_-]+)\/exec$/);
      if (req.method === "POST" && projExecMatch) {
        const body = await readJsonBody(req);
        const folderIndex = body.folderIndex ?? 0;
        const rootReal = resolveProjectFolder(
          lsClient,
          projExecMatch[1],
          folderIndex,
          await listAllProjects({ includeSidecars: false })
        );
        const result = await execProjectCommand({
          rootRealPath: rootReal,
          projectId: projExecMatch[1],
          command: body.command,
          timeoutMs: body.timeoutMs,
          commandHistory,
        });
        logBuffer.push(
          "INFO",
          `exec [${projExecMatch[1]}] exit=${result.exitCode} (${result.durationMs}ms): ${result.command}`
        );
        sendJson(res, 200, result);
        return;
      }

      // GET /api/conversations (unified ACP + Antigravity Desktop)
      if (req.method === "GET" && pathname === "/api/conversations") {
        const projectId = url.searchParams.get("projectId") || undefined;
        const pageToken = url.searchParams.get("pageToken") || undefined;
        const pageSize = Number(url.searchParams.get("pageSize") || 50);
        const includeArchived = url.searchParams.get("includeArchived") === "true";

        const acpConversations = syncDb.listSessions({ projectId, includeArchived });
        const claudeConversations = resolvedClaudeStore.listConversations({
          projectId,
          includeArchived,
        });
        const grokbotConversations = await resolvedGrokbotStore.listConversations({
          projectId,
        });
        let lsConversations = [];
        let nextPageToken = null;
        if (
          !projectId ||
          (!ClaudeStore.isClaudeProjectId(projectId) &&
            !GrokbotStore.isGrokbotProjectId(projectId))
        ) {
          try {
            const result = await lsClient.listConversations({
              projectId,
              pageToken,
              pageSize,
              includeArchived,
            });
            lsConversations = result.conversations.map(tagLsConversation);
            nextPageToken = result.nextPageToken;
          } catch {
            // Antigravity Desktop App may be closed; still return ACP, Claude & Grok Bot conversations cleanly.
          }
        }

        const merged = sortConversationsByUpdated([
          ...acpConversations,
          ...claudeConversations,
          ...grokbotConversations,
          ...lsConversations,
        ]);
        sendJson(res, 200, { conversations: merged, nextPageToken });
        return;
      }

      // POST /api/conversations
      if (req.method === "POST" && pathname === "/api/conversations") {
        const body = await readJsonBody(req);
        const attachmentMetas = attachmentStore.resolveAttachmentMetas(body.attachmentIds);
        const promptText = attachmentStore.buildPromptWithAttachments(
          body.prompt || "",
          attachmentMetas
        );

        let requestedAgentId = body.agentId ? String(body.agentId) : "";
        if (!requestedAgentId) {
          const detected = await detectAgents({ lsClient, customAgents });
          requestedAgentId = detected.defaultAgentId;
        }

        if (requestedAgentId === "antigravity-desktop") {
          const conversation = tagLsConversation(
            await lsClient.createConversation({
              projectId: body.projectId || undefined,
              title: body.title || undefined,
              model: body.model || undefined,
              promptText,
            })
          );
          sendJson(res, 201, { conversation });
          return;
        }

        if (requestedAgentId === "grok-bot") {
          const grokConvs = await resolvedGrokbotStore.listConversations({
            projectId: body.projectId || undefined,
          });
          const targetConv = grokConvs[0] || resolvedGrokbotStore._placeholderConversation();
          if ((body.prompt && String(body.prompt).trim()) || attachmentMetas.length > 0) {
            await resolvedGrokbotStore.sendMessage({
              conversationId: targetConv.id,
              promptText: body.prompt || "",
              attachmentPaths: attachmentMetas.map((m) => m.storedPath),
            });
          }
          sendJson(res, 201, { conversation: targetConv });
          return;
        }

        // Resolve project folder for ACP cwd
        let cwd = process.cwd();
        if (body.projectId) {
          const projects = await listAllProjects({ includeSidecars: false });
          const proj = projects.find((p) => p.id === body.projectId);
          if (proj?.folders?.[0] && fs.existsSync(proj.folders[0])) {
            cwd = proj.folders[0];
          }
        }

        const conversation = await resolvedAcpManager.createSession({
          agentId: requestedAgentId,
          projectId: body.projectId || null,
          cwd,
          title: body.title || "",
          model: body.model || null,
          promptText,
        });
        sendJson(res, 201, { conversation });
        return;
      }

      // POST /api/attachments (JSON base64)
      if (req.method === "POST" && pathname === "/api/attachments") {
        const body = await readJsonBody(req);
        if (!body.dataBase64) {
          sendJson(res, 400, { error: "dataBase64 is required" });
          return;
        }
        const buffer = Buffer.from(String(body.dataBase64), "base64");
        if (buffer.length > MAX_UPLOAD_BYTES) {
          sendJson(res, 413, { error: "Attachment exceeds 50 MB limit" });
          return;
        }
        const attachment = attachmentStore.saveAttachment({
          filename: body.filename || "attachment.bin",
          mimeType: body.mimeType || undefined,
          buffer,
          conversationId: body.conversationId || null,
        });
        sendJson(res, 201, { attachment });
        return;
      }

      // POST /api/attachments/raw (binary)
      if (req.method === "POST" && pathname === "/api/attachments/raw") {
        const rawFilename = req.headers["x-filename"] || "attachment.bin";
        let decodedFilename = String(rawFilename);
        try {
          decodedFilename = decodeURIComponent(decodedFilename);
        } catch {
          // Keep raw string
        }
        const mimeType = req.headers["content-type"] || undefined;
        const conversationId = req.headers["x-conversation-id"] || null;
        const buffer = await readBuffer(req, MAX_UPLOAD_BYTES);
        if (buffer.length === 0) {
          sendJson(res, 400, { error: "Empty upload body" });
          return;
        }
        const attachment = attachmentStore.saveAttachment({
          filename: decodedFilename,
          mimeType,
          buffer,
          conversationId: conversationId ? String(conversationId) : null,
        });
        sendJson(res, 201, { attachment });
        return;
      }

      // GET /api/attachments/:id
      const attMatch = pathname.match(/^\/api\/attachments\/([a-f0-9-]+)$/i);
      if (req.method === "GET" && attMatch) {
        const result = attachmentStore.getAttachmentStream(attMatch[1]);
        if (!result) {
          sendJson(res, 404, { error: "Attachment not found" });
          return;
        }
        res.statusCode = 200;
        res.setHeader("Content-Type", result.meta.mimeType);
        res.setHeader("Content-Length", result.meta.sizeBytes);
        res.setHeader(
          "Content-Disposition",
          `inline; filename="${result.meta.filename.replace(/"/g, "_")}"`
        );
        res.setHeader("Cache-Control", "private, max-age=86400");
        result.stream.pipe(res);
        return;
      }

      // GET /api/conversations/:id/artifacts/:name
      const artifactMatch = pathname.match(
        /^\/api\/conversations\/([A-Za-z0-9_-]+)\/artifacts\/(.+)$/
      );
      if (req.method === "GET" && artifactMatch) {
        const convId = artifactMatch[1];
        const artifactName = decodeURIComponent(artifactMatch[2]);
        const file = getArtifactFile(convId, artifactName, brainRoot);
        if (!file) {
          sendJson(res, 404, { error: "Artifact not found" });
          return;
        }
        res.statusCode = 200;
        res.setHeader("Content-Type", file.mimeType);
        res.setHeader("Content-Length", file.sizeBytes);
        res.setHeader(
          "Content-Disposition",
          `inline; filename="${file.name.replace(/"/g, "_")}"`
        );
        fs.createReadStream(file.fullPath).pipe(res);
        return;
      }

      // GET /api/conversations/:id/events?afterSeq=<n>
      const eventsMatch = pathname.match(/^\/api\/conversations\/([A-Za-z0-9_-]+)\/events$/);
      if (req.method === "GET" && eventsMatch) {
        const convId = eventsMatch[1];
        const afterSeq = Number(url.searchParams.get("afterSeq") || 0);
        const limit = Number(url.searchParams.get("limit") || 500);
        if (!AcpManager.isAcpSessionId(convId) && syncDb.getLatestSeq(convId) === 0) {
          try {
            if (ClaudeStore.isClaudeSessionId(convId)) {
              const conversation = resolvedClaudeStore.getConversation(convId);
              if (conversation) {
                const messages = resolvedClaudeStore.parseMessages(convId);
                syncDb.syncTranscriptSnapshot(convId, conversation, messages);
              }
            } else if (GrokbotStore.isGrokbotSessionId(convId)) {
              const detail = await resolvedGrokbotStore.getConversationDetail(convId);
              if (detail) {
                syncDb.syncTranscriptSnapshot(convId, detail.conversation, detail.messages);
              }
            } else {
              const conversation = tagLsConversation(await lsClient.getConversation(convId));
              const messages = parseTranscript(convId, brainRoot);
              syncDb.syncTranscriptSnapshot(convId, conversation, messages);
            }
          } catch {
            // Leave existing sync events empty if LS is offline
          }
        }
        const delta = syncDb.getEventsAfter(convId, afterSeq, limit);
        sendJson(res, 200, delta);
        return;
      }

      // GET /api/conversations/:id/stream (SSE with monotonic seq)
      const streamMatch = pathname.match(/^\/api\/conversations\/([A-Za-z0-9_-]+)\/stream$/);
      if (req.method === "GET" && streamMatch) {
        const convId = streamMatch[1];
        res.statusCode = 200;
        res.setHeader("Content-Type", "text/event-stream; charset=utf-8");
        res.setHeader("Cache-Control", "no-cache, no-transform");
        res.setHeader("Connection", "keep-alive");
        res.setHeader("X-Accel-Buffering", "no");
        res.flushHeaders?.();

        let closed = false;
        let lastKey = "";
        let lastFingerprint = "";
        let lastStateCheck = 0;
        let cachedConversation = null;

        const isAcp = AcpManager.isAcpSessionId(convId);
        const isClaude = ClaudeStore.isClaudeSessionId(convId);
        const isGrokbot = GrokbotStore.isGrokbotSessionId(convId);

        if (isGrokbot) {
          const sendGrokbotSnapshotIfChanged = async (force = false) => {
            if (closed) return;
            try {
              const detail = await resolvedGrokbotStore.getConversationDetail(convId);
              if (!detail) {
                if (force) writeSseEvent(res, "error", { error: "Grok Bot session not found" });
                return;
              }
              const lastMsg = detail.messages[detail.messages.length - 1];
              const key = [
                detail.conversation.state?.runState || "",
                detail.messages.length,
                lastMsg?.id || "",
                lastMsg?.text?.length || 0,
                lastMsg?.isComplete ? "1" : "0",
              ].join("|");
              if (force || key !== lastKey) {
                lastKey = key;
                const seq = syncDb.syncTranscriptSnapshot(
                  convId,
                  detail.conversation,
                  detail.messages
                );
                writeSseEvent(res, "snapshot", {
                  conversation: detail.conversation,
                  messages: detail.messages,
                  artifacts: [],
                  seq,
                  lastActivityAt: resolveLastActivityAt(convId, detail.conversation),
                });
              }
            } catch (err) {
              if (force) writeSseEvent(res, "error", { error: err.message });
            }
          };
          await sendGrokbotSnapshotIfChanged(true);
          const pollTimer = setInterval(() => void sendGrokbotSnapshotIfChanged(false), 1500);
          const heartbeatTimer = setInterval(() => {
            if (!closed) res.write(": heartbeat\n\n");
          }, 15000);
          req.on("close", () => {
            closed = true;
            clearInterval(pollTimer);
            clearInterval(heartbeatTimer);
          });
          return;
        }

        if (isClaude) {
          const sendClaudeSnapshotIfChanged = (force = false) => {
            if (closed) return;
            const fp = resolvedClaudeStore.getTranscriptFingerprint(convId);
            if (!force && fp === lastFingerprint) return;
            const conversation = resolvedClaudeStore.getConversation(convId);
            if (!conversation) {
              if (force) writeSseEvent(res, "error", { error: "Claude session not found" });
              return;
            }
            const messages = resolvedClaudeStore.parseMessages(convId);
            const lastMsg = messages[messages.length - 1];
            const key = [
              conversation.state?.runState || "",
              conversation.annotations?.title || "",
              messages.length,
              lastMsg?.text?.length || 0,
              lastMsg?.toolCalls?.length || 0,
              fp,
            ].join("|");
            if (force || key !== lastKey) {
              lastKey = key;
              lastFingerprint = fp;
              const seq = syncDb.syncTranscriptSnapshot(convId, conversation, messages);
              writeSseEvent(res, "snapshot", {
                conversation,
                messages,
                artifacts: [],
                seq,
                lastActivityAt: resolveLastActivityAt(convId, conversation),
              });
            }
          };
          sendClaudeSnapshotIfChanged(true);
          const pollTimer = setInterval(() => sendClaudeSnapshotIfChanged(false), 750);
          const heartbeatTimer = setInterval(() => {
            if (!closed) res.write(": heartbeat\n\n");
          }, 15000);
          req.on("close", () => {
            closed = true;
            clearInterval(pollTimer);
            clearInterval(heartbeatTimer);
          });
          return;
        }

        if (isAcp) {
          const sendAcpSnapshot = () => {
            if (closed) return;
            const conversation = syncDb.getSession(convId);
            if (!conversation) {
              writeSseEvent(res, "error", { error: "ACP session not found" });
              return;
            }
            const messages = syncDb.getMessages(convId);
            const seq = syncDb.getLatestSeq(convId);
            writeSseEvent(res, "snapshot", {
              conversation,
              messages,
              artifacts: [],
              seq,
              lastActivityAt: resolveLastActivityAt(convId, conversation),
            });
          };
          sendAcpSnapshot();

          const onSessionEvent = () => {
            sendAcpSnapshot();
          };
          syncDb.events.on(`session:${convId}`, onSessionEvent);
          const heartbeatTimer = setInterval(() => {
            if (!closed) res.write(": heartbeat\n\n");
          }, 15000);
          req.on("close", () => {
            closed = true;
            syncDb.events.off(`session:${convId}`, onSessionEvent);
            clearInterval(heartbeatTimer);
          });
          return;
        }

        const sendSnapshotIfChanged = async (force = false) => {
          if (closed) return;
          const fp = getTranscriptFingerprint(convId, brainRoot);
          const now = Date.now();
          const needConvCheck = force || !cachedConversation || now - lastStateCheck >= 1500;
          if (!force && fp === lastFingerprint && !needConvCheck) return;

          if (needConvCheck) {
            try {
              cachedConversation = tagLsConversation(await lsClient.getConversation(convId));
              lastStateCheck = now;
            } catch (err) {
              if (force) {
                writeSseEvent(res, "error", { error: err.message });
              }
              return;
            }
          }

          const messages = parseTranscript(convId, brainRoot);
          const artifacts = listArtifacts(convId, brainRoot);
          const lastMsg = messages[messages.length - 1];
          const key = [
            cachedConversation?.state?.runState || "",
            cachedConversation?.state?.updateTime || "",
            cachedConversation?.annotations?.title || "",
            messages.length,
            lastMsg?.text?.length || 0,
            lastMsg?.toolCalls?.length || 0,
            artifacts.length,
            fp,
          ].join("|");

          if (force || key !== lastKey) {
            lastKey = key;
            lastFingerprint = fp;
            const seq = syncDb.syncTranscriptSnapshot(convId, cachedConversation, messages);
            writeSseEvent(res, "snapshot", {
              conversation: cachedConversation,
              messages,
              artifacts,
              seq,
              lastActivityAt: resolveLastActivityAt(convId, cachedConversation),
            });
          }
        };

        await sendSnapshotIfChanged(true);

        const pollTimer = setInterval(() => {
          void sendSnapshotIfChanged(false);
        }, 750);
        const heartbeatTimer = setInterval(() => {
          if (!closed) res.write(": heartbeat\n\n");
        }, 15000);

        req.on("close", () => {
          closed = true;
          clearInterval(pollTimer);
          clearInterval(heartbeatTimer);
        });
        return;
      }

      // POST /api/conversations/:id/cancel
      const cancelMatch = pathname.match(/^\/api\/conversations\/([A-Za-z0-9_-]+)\/cancel$/);
      if (req.method === "POST" && cancelMatch) {
        const convId = cancelMatch[1];
        if (AcpManager.isAcpSessionId(convId)) {
          sendJson(res, 200, resolvedAcpManager.cancelTurn(convId));
          return;
        }
        if (ClaudeStore.isClaudeSessionId(convId)) {
          sendJson(res, 200, resolvedClaudeStore.cancelRun(convId));
          return;
        }
        sendJson(res, 200, {
          ok: true,
          cancelled: false,
          desktopManaged: true,
          message:
            "This agent runs inside its desktop window; stop or approve it on your computer.",
        });
        return;
      }

      // POST /api/conversations/:id/messages
      const msgMatch = pathname.match(/^\/api\/conversations\/([A-Za-z0-9_-]+)\/messages$/);
      if (req.method === "POST" && msgMatch) {
        const convId = msgMatch[1];
        const body = await readJsonBody(req);
        const attachmentMetas = attachmentStore.resolveAttachmentMetas(body.attachmentIds);
        const promptText = attachmentStore.buildPromptWithAttachments(
          body.prompt || "",
          attachmentMetas
        );
        if (!promptText) {
          sendJson(res, 400, { error: "Prompt or attachment is required" });
          return;
        }
        if (AcpManager.isAcpSessionId(convId)) {
          await resolvedAcpManager.sendMessage({
            conversationId: convId,
            promptText,
            model: body.model || undefined,
          });
          sendJson(res, 200, { ok: true });
          return;
        }
        if (ClaudeStore.isClaudeSessionId(convId)) {
          await resolvedClaudeStore.sendMessage({
            conversationId: convId,
            promptText,
            model: body.model || undefined,
          });
          sendJson(res, 200, { ok: true });
          return;
        }
        if (GrokbotStore.isGrokbotSessionId(convId)) {
          await resolvedGrokbotStore.sendMessage({
            conversationId: convId,
            promptText: body.prompt || "",
            attachmentPaths: attachmentMetas.map((m) => m.storedPath),
          });
          sendJson(res, 200, { ok: true });
          return;
        }
        await lsClient.sendMessage({
          conversationId: convId,
          promptText,
          model: body.model || undefined,
          title: body.title || undefined,
        });
        sendJson(res, 200, { ok: true });
        return;
      }

      // GET / PATCH / DELETE /api/conversations/:id
      const convMatch = pathname.match(/^\/api\/conversations\/([A-Za-z0-9_-]+)$/);
      if (convMatch) {
        const convId = convMatch[1];
        const isAcp = AcpManager.isAcpSessionId(convId);
        const isClaude = ClaudeStore.isClaudeSessionId(convId);
        const isGrokbot = GrokbotStore.isGrokbotSessionId(convId);

        if (req.method === "GET") {
          if (isAcp) {
            const conversation = syncDb.getSession(convId);
            if (!conversation) {
              sendJson(res, 404, { error: "Conversation not found" });
              return;
            }
            const messages = syncDb.getMessages(convId);
            const seq = syncDb.getLatestSeq(convId);
            sendJson(res, 200, {
              conversation,
              messages,
              artifacts: [],
              seq,
              lastActivityAt: resolveLastActivityAt(convId, conversation),
            });
            return;
          }
          if (isClaude) {
            const conversation = resolvedClaudeStore.getConversation(convId);
            if (!conversation) {
              sendJson(res, 404, { error: "Claude conversation not found" });
              return;
            }
            const messages = resolvedClaudeStore.parseMessages(convId);
            const seq = syncDb.syncTranscriptSnapshot(convId, conversation, messages);
            sendJson(res, 200, {
              conversation,
              messages,
              artifacts: [],
              seq,
              lastActivityAt: resolveLastActivityAt(convId, conversation),
            });
            return;
          }
          if (isGrokbot) {
            const detail = await resolvedGrokbotStore.getConversationDetail(convId);
            if (!detail) {
              sendJson(res, 404, { error: "Grok Bot conversation not found" });
              return;
            }
            const seq = syncDb.syncTranscriptSnapshot(
              convId,
              detail.conversation,
              detail.messages
            );
            sendJson(res, 200, {
              conversation: detail.conversation,
              messages: detail.messages,
              artifacts: [],
              seq,
              lastActivityAt: resolveLastActivityAt(convId, detail.conversation),
            });
            return;
          }
          const conversation = tagLsConversation(await lsClient.getConversation(convId));
          const messages = parseTranscript(convId, brainRoot);
          const artifacts = listArtifacts(convId, brainRoot);
          const seq = syncDb.syncTranscriptSnapshot(convId, conversation, messages);
          sendJson(res, 200, {
            conversation,
            messages,
            artifacts,
            seq,
            lastActivityAt: resolveLastActivityAt(convId, conversation),
          });
          return;
        }

        if (req.method === "PATCH") {
          const body = await readJsonBody(req);
          const annotations = {};
          for (const key of ["title", "pinned", "starred", "archived", "tags", "conversationGroupId"]) {
            if (body[key] !== undefined) annotations[key] = body[key];
          }
          if (isAcp) {
            const conversation = syncDb.updateSessionAnnotations(convId, annotations);
            if (!conversation) {
              sendJson(res, 404, { error: "Conversation not found" });
              return;
            }
            sendJson(res, 200, { conversation });
            return;
          }
          if (isClaude) {
            const conversation = resolvedClaudeStore.updateAnnotations(convId, annotations);
            if (!conversation) {
              sendJson(res, 404, { error: "Claude conversation not found" });
              return;
            }
            sendJson(res, 200, { conversation });
            return;
          }
          const conversation = tagLsConversation(await lsClient.updateConversation(convId, annotations));
          sendJson(res, 200, { conversation });
          return;
        }

        if (req.method === "DELETE") {
          if (isAcp) {
            resolvedAcpManager.deleteSession(convId);
            sendJson(res, 200, { ok: true });
            return;
          }
          if (isClaude) {
            resolvedClaudeStore.updateAnnotations(convId, { archived: true });
            sendJson(res, 200, { ok: true });
            return;
          }
          await lsClient.deleteConversation(convId);
          sendJson(res, 200, { ok: true });
          return;
        }
      }

      sendJson(res, 404, { error: `Not found: ${req.method} ${pathname}` });
    } catch (err) {
      const status = Number(err?.statusCode) || 500;
      logBuffer.push(
        status >= 500 ? "ERROR" : "WARN",
        `${req.method} ${pathname} -> ${status}: ${err?.message || "Internal server error"}`
      );
      sendJson(res, status, { error: err?.message || "Internal server error" });
    }
  });

  server.sauma = {
    syncDb,
    acpManager: resolvedAcpManager,
    claudeStore: resolvedClaudeStore,
    grokbotStore: resolvedGrokbotStore,
    pairingManager,
  };
  return server;
}
