import http from "node:http";
import fs from "node:fs";
import crypto from "node:crypto";
import { getLanAddresses } from "./config.mjs";
import { PairingManager } from "./pairing.mjs";
import { renderQrTerminal } from "./qr.mjs";
import { SilmuSyncDB } from "./syncDb.mjs";
import { AcpManager, detectAgents } from "./acpAdapter.mjs";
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
  syncDb = new SilmuSyncDB(config.syncDbPath || ":memory:"),
  customAgents = [],
  acpManager = null,
  logBuffer = new LogRingBuffer(),
  commandHistory = new CommandHistory(),
}) {
  const resolvedAcpManager =
    acpManager || new AcpManager({ syncDb, customAgents, logBuffer });
  const startedAt = Date.now();
  logBuffer.push("INFO", `Silmu Bridge initialized for ${config.machineName}`);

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
      // Unauthenticated health/discovery ping
      if (req.method === "GET" && pathname === "/api/ping") {
        sendJson(res, 200, {
          ok: true,
          service: "silmu-bridge",
          version: "1.2.0",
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
        const projects = lsClient.listProjects({ includeSidecars: false });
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
        const lanUrls = getLanAddresses().map((info) => ({
          ...info,
          url: `http://${info.address}:${port}`,
        }));
        const primaryHost = lanUrls[0]?.address || "127.0.0.1";
        const primaryUrl = lanUrls[0]?.url || `http://localhost:${port}`;
        const activeCode = pairingManager.getActiveCode();
        const pairingUri = pairingManager.buildPairingUri({ host: primaryHost, port });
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
        const projects = lsClient.listProjects({ includeSidecars: false });
        sendJson(res, 200, {
          machineName: config.machineName,
          platform: process.platform,
          bridgeVersion: "1.2.0",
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
        const projects = lsClient.listProjects({ includeSidecars: false });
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
        const projects = lsClient.listProjects({ includeSidecars });
        sendJson(res, 200, { projects });
        return;
      }

      // GET /api/projects/:id/files
      const projFilesMatch = pathname.match(/^\/api\/projects\/([A-Za-z0-9_-]+)\/files$/);
      if (req.method === "GET" && projFilesMatch) {
        const folderIndex = url.searchParams.get("folderIndex") || "0";
        const relPath = url.searchParams.get("path") || "";
        const rootReal = resolveProjectFolder(lsClient, projFilesMatch[1], folderIndex);
        sendJson(res, 200, listProjectFiles(rootReal, relPath));
        return;
      }

      // GET /api/projects/:id/file
      const projFileMatch = pathname.match(/^\/api\/projects\/([A-Za-z0-9_-]+)\/file$/);
      if (req.method === "GET" && projFileMatch) {
        const folderIndex = url.searchParams.get("folderIndex") || "0";
        const relPath = url.searchParams.get("path") || "";
        const rootReal = resolveProjectFolder(lsClient, projFileMatch[1], folderIndex);
        sendJson(res, 200, readProjectFile(rootReal, relPath));
        return;
      }

      // GET /api/projects/:id/diff
      const projDiffMatch = pathname.match(/^\/api\/projects\/([A-Za-z0-9_-]+)\/diff$/);
      if (req.method === "GET" && projDiffMatch) {
        const folderIndex = url.searchParams.get("folderIndex") || "0";
        const rootReal = resolveProjectFolder(lsClient, projDiffMatch[1], folderIndex);
        const diff = await getProjectGitDiff(rootReal);
        sendJson(res, 200, diff);
        return;
      }

      // POST /api/projects/:id/exec
      const projExecMatch = pathname.match(/^\/api\/projects\/([A-Za-z0-9_-]+)\/exec$/);
      if (req.method === "POST" && projExecMatch) {
        const body = await readJsonBody(req);
        const folderIndex = body.folderIndex ?? 0;
        const rootReal = resolveProjectFolder(lsClient, projExecMatch[1], folderIndex);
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
        let lsConversations = [];
        let nextPageToken = null;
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
          // Antigravity Desktop App may be closed; still return ACP conversations cleanly.
        }

        const merged = sortConversationsByUpdated([...acpConversations, ...lsConversations]);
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

        // Resolve project folder for ACP cwd
        let cwd = process.cwd();
        if (body.projectId) {
          const projects = lsClient.listProjects({ includeSidecars: false });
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
            const conversation = tagLsConversation(await lsClient.getConversation(convId));
            const messages = parseTranscript(convId, brainRoot);
            syncDb.syncTranscriptSnapshot(convId, conversation, messages);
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

        if (req.method === "GET") {
          if (isAcp) {
            const conversation = syncDb.getSession(convId);
            if (!conversation) {
              sendJson(res, 404, { error: "Conversation not found" });
              return;
            }
            const messages = syncDb.getMessages(convId);
            const seq = syncDb.getLatestSeq(convId);
            sendJson(res, 200, { conversation, messages, artifacts: [], seq });
            return;
          }
          const conversation = tagLsConversation(await lsClient.getConversation(convId));
          const messages = parseTranscript(convId, brainRoot);
          const artifacts = listArtifacts(convId, brainRoot);
          const seq = syncDb.syncTranscriptSnapshot(convId, conversation, messages);
          sendJson(res, 200, { conversation, messages, artifacts, seq });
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

  server.silmu = { syncDb, acpManager: resolvedAcpManager, pairingManager };
  return server;
}
