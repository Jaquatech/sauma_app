import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFile } from "node:child_process";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);
import { loadConfig, getLanAddresses } from "../src/config.mjs";
import { AntigravityLSClient } from "../src/lsClient.mjs";
import { AttachmentStore } from "../src/attachments.mjs";
import { PairingManager } from "../src/pairing.mjs";
import { encodeQrMatrix, renderQrTerminal, renderQrBmp, renderQrPng } from "../src/qr.mjs";
import { SaumaSyncDB } from "../src/syncDb.mjs";
import { AcpManager } from "../src/acpAdapter.mjs";
import { parseTranscriptText } from "../src/transcriptParser.mjs";
import { ClaudeStore, cleanClaudeUserText, parseClaudeTranscriptText } from "../src/claudeStore.mjs";
import { GrokbotStore, encodeBase32Key } from "../src/grokbotStore.mjs";
import { redactSensitive } from "../src/diagnostics.mjs";
import { createBridgeServer } from "../src/httpServer.mjs";

const MOCK_ACP_SCRIPT = `
import readline from "node:readline";
const rl = readline.createInterface({ input: process.stdin });
function send(obj) { process.stdout.write(JSON.stringify(obj) + "\\n"); }
rl.on("line", (line) => {
  const trimmed = line.trim();
  if (!trimmed) return;
  const msg = JSON.parse(trimmed);
  if (msg.method === "initialize") {
    send({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1, agentCapabilities: {} } });
    return;
  }
  if (msg.method === "session/new") {
    send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: "mock-remote-1" } });
    return;
  }
  if (msg.method === "session/prompt") {
    const text = msg.params?.prompt?.[0]?.text || "";
    if (text === "hang-forever") {
      return;
    }
    send({ jsonrpc: "2.0", method: "session/update", params: { sessionId: "mock-remote-1", update: { sessionUpdate: "agent_thought_chunk", content: { type: "text", text: "Thinking about request..." } } } });
    send({ jsonrpc: "2.0", method: "session/update", params: { sessionId: "mock-remote-1", update: { sessionUpdate: "tool_call", toolCallId: "tc1", title: "read_file", kind: "read", status: "completed" } } });
    send({ jsonrpc: "2.0", method: "session/update", params: { sessionId: "mock-remote-1", update: { sessionUpdate: "agent_message_chunk", content: { type: "text", text: "Hello from mock ACP! " } } } });
    send({ jsonrpc: "2.0", method: "session/update", params: { sessionId: "mock-remote-1", update: { sessionUpdate: "agent_message_chunk", content: { type: "text", text: "Echo: " + text } } } });
    send({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } });
    return;
  }
});
`;

test("parseTranscriptText strips metadata, extracts attachments, and groups model steps", () => {
  const sampleLines = [
    {
      step_index: 0,
      source: "USER_EXPLICIT",
      type: "USER_INPUT",
      created_at: "2026-12-21T11:00:00Z",
      content: [
        "<USER_REQUEST>",
        "Please review this screenshot.",
        "",
        "[Attached File: screen.png | id=11111111-2222-3333-4444-555555555555 | mime=image/png | size=1234 | path=C:/example/attachments/1111/screen.png]",
        "(Use read_file on the attached file path(s) above to view or inspect them.)",
        "</USER_REQUEST>",
        "<ADDITIONAL_METADATA>time=now</ADDITIONAL_METADATA>",
      ].join("\n"),
    },
    {
      step_index: 1,
      source: "MODEL",
      type: "PLANNER_RESPONSE",
      model: "gemini-4-carbon-medium",
      created_at: "2026-12-21T11:00:02Z",
      thinking: "Reading the screenshot first.",
      tool_calls: [{ name: "read_file", args: { Path: '"C:\\\\temp\\\\screen.png"' } }],
    },
    {
      step_index: 2,
      source: "MODEL",
      type: "GENERIC",
      content: "raw tool output should be omitted",
    },
    {
      step_index: 3,
      source: "MODEL",
      type: "PLANNER_RESPONSE",
      model: "gemini-4-carbon-medium",
      created_at: "2026-12-21T11:00:05Z",
      thinking: "Now summarizing.",
      content: "Looks great! Here is the summary.",
    },
  ];

  const messages = parseTranscriptText(
    sampleLines.map((o) => JSON.stringify(o)).join("\n") + "\n{incomplete-json"
  );

  assert.equal(messages.length, 2);
  assert.equal(messages[0].role, "user");
  assert.equal(messages[0].text, "Please review this screenshot.");
  assert.equal(messages[0].attachments.length, 1);
  assert.equal(messages[0].attachments[0].filename, "screen.png");
  assert.equal(messages[0].attachments[0].mimeType, "image/png");
  assert.equal(messages[0].attachments[0].sizeBytes, 1234);

  assert.equal(messages[1].role, "assistant");
  assert.equal(messages[1].text, "Looks great! Here is the summary.");
  assert.match(messages[1].thinking, /Reading the screenshot first/);
  assert.match(messages[1].thinking, /Now summarizing/);
  assert.equal(messages[1].toolCalls.length, 1);
  assert.equal(messages[1].toolCalls[0].name, "read_file");
  assert.equal(messages[1].toolCalls[0].summary, "screen.png");
  assert.equal(messages[1].isComplete, true);
});

test("parseTranscriptText extracts Sauma iOS SYSTEM_MESSAGE replies with attachments", () => {
  const entry = {
    step_index: 99,
    source: "SYSTEM",
    type: "SYSTEM_MESSAGE",
    created_at: "2026-12-21T20:25:00Z",
    content: [
      "User reply from Sauma iOS:",
      "[SAUMA_USER_MESSAGE_START]",
      "Please check this photo.",
      "",
      "[Attached File: photo.jpg | id=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee | mime=image/jpeg | size=4096 | path=C:/example/photo.jpg]",
      "(Use read_file on the attached file path(s) above to view or inspect them.)",
      "[SAUMA_USER_MESSAGE_END]",
    ].join("\n"),
  };
  const messages = parseTranscriptText(JSON.stringify(entry));
  assert.equal(messages.length, 1);
  assert.equal(messages[0].role, "user");
  assert.equal(messages[0].text, "Please check this photo.");
  assert.equal(messages[0].attachments.length, 1);
  assert.equal(messages[0].attachments[0].filename, "photo.jpg");
});

test("ClaudeStore discovers ~/.claude/projects, unwraps <wake> XML, and parses transcripts", () => {
  const tmpClaude = fs.mkdtempSync(path.join(os.tmpdir(), "sauma-claude-test-"));
  try {
    const slugDir = path.join(tmpClaude, "projects", "C--Tools-softico-archive");
    fs.mkdirSync(slugDir, { recursive: true });
    const sessionUuid = "f383442f-d55a-45fb-be00-339b38604de0";
    const jsonlLines = [
      JSON.stringify({ type: "tools-used", sessionId: sessionUuid, tools: [] }),
      JSON.stringify({
        type: "user",
        isSidechain: false,
        isMeta: false,
        uuid: "u-1",
        timestamp: "2026-12-20T10:00:00Z",
        cwd: "C:\\Tools\\softico_archive",
        sessionId: sessionUuid,
        message: {
          role: "user",
          content:
            '<wake reason="mention"><project id="chan_1"><message trigger="true" from="human">Check customer query &amp; don&#39;t reset passwords.</message></project></wake>',
        },
      }),
      JSON.stringify({
        type: "assistant",
        isSidechain: false,
        uuid: "a-1",
        timestamp: "2026-12-20T10:00:02Z",
        cwd: "C:\\Tools\\softico_archive",
        message: {
          role: "assistant",
          model: "claude-sonnet-4-5",
          content: [{ type: "thinking", thinking: "Inspecting archive queries..." }],
        },
      }),
      JSON.stringify({
        type: "assistant",
        isSidechain: false,
        uuid: "a-2",
        timestamp: "2026-12-20T10:00:04Z",
        cwd: "C:\\Tools\\softico_archive",
        message: {
          role: "assistant",
          model: "claude-sonnet-4-5",
          content: [
            { type: "tool_use", id: "toolu_1", name: "Read", input: { file_path: "C:\\Tools\\softico_archive\\src\\db.ts" } },
            { type: "text", text: "Verified the customer query in `db.ts`." },
          ],
        },
      }),
    ];
    fs.writeFileSync(path.join(slugDir, `${sessionUuid}.jsonl`), jsonlLines.join("\n") + "\n", "utf8");

    // Also verify -wt-* worktree rollup + Claude Desktop session title & extra folders
    const wtDir = path.join(tmpClaude, "projects", "C--Tools-nordveil-wt-13b-dqui");
    fs.mkdirSync(wtDir, { recursive: true });
    const wtSession = "11112222-3333-4444-5555-666677778888";
    fs.writeFileSync(
      path.join(wtDir, `${wtSession}.jsonl`),
      JSON.stringify({
        type: "user",
        isSidechain: false,
        isMeta: false,
        uuid: "u-wt",
        timestamp: "2026-12-21T01:00:00Z",
        cwd: "C:\\Tools\\nordveil",
        sessionId: wtSession,
        message: { role: "user", content: "Run nordveil smoke test" },
      }) + "\n",
      "utf8"
    );

    const desktopDir = path.join(tmpClaude, "desktop-data");
    const ccsUserDir = path.join(desktopDir, "claude-code-sessions", "org1", "user1");
    const extraWorkspace = path.join(tmpClaude, "shamaani");
    fs.mkdirSync(ccsUserDir, { recursive: true });
    fs.mkdirSync(extraWorkspace, { recursive: true });
    fs.writeFileSync(
      path.join(ccsUserDir, "local_1.json"),
      JSON.stringify({
        cliSessionId: sessionUuid,
        title: "Build index-backed list sort",
        cwd: "C:\\Tools\\softico_archive",
        lastActivityAt: 1797890000000,
      }),
      "utf8"
    );
    const lamsUserDir = path.join(desktopDir, "local-agent-mode-sessions", "org1", "user1");
    fs.mkdirSync(lamsUserDir, { recursive: true });
    fs.writeFileSync(
      path.join(lamsUserDir, "remote-session-spaces.json"),
      JSON.stringify({ entries: [{ sessionId: "s1", folders: [extraWorkspace] }] }),
      "utf8"
    );

    const store = new ClaudeStore({ claudeDir: tmpClaude, claudeDesktopDataDir: desktopDir });
    const projs = store.listProjects();
    assert.equal(projs.length, 3);
    assert.ok(projs.some((p) => p.name === "softico_archive"));
    assert.ok(projs.some((p) => p.name === "nordveil" && p.id === "claude_proj_C--Tools-nordveil"));
    assert.ok(projs.some((p) => p.name === "shamaani"));

    const convs = store.listConversations();
    assert.equal(convs.length, 2);
    const softicoConv = convs.find((c) => c.id === `claude_${sessionUuid}`);
    assert.equal(softicoConv.annotations.title, "Build index-backed list sort");

    const msgs = store.parseMessages(`claude_${sessionUuid}`);
    assert.equal(msgs.length, 2);
    assert.equal(msgs[0].role, "user");
    assert.equal(msgs[0].text, "Check customer query & don't reset passwords.");
    assert.equal(msgs[1].role, "assistant");
    assert.match(msgs[1].thinking, /Inspecting archive queries/);
    assert.equal(msgs[1].toolCalls.length, 1);
    assert.equal(msgs[1].toolCalls[0].summary, "db.ts");
    assert.match(msgs[1].text, /Verified the customer query/);
  } finally {
    fs.rmSync(tmpClaude, { recursive: true, force: true });
  }
});

test("GrokbotStore lists bots, reads messages, and sends replies with file attachments", async () => {
  const sentCalls = [];
  const grokStore = new GrokbotStore({
    installed: true,
    cdpCheck: async () => true,
    runner: async (args) => {
      if (args[0] === "bots") {
        return [
          {
            id: "bot-alpha",
            name: "Alpha Researcher",
            description: "Daily market & code bot",
            running: false,
            lastActivity: "2026-12-21T22:00:00Z",
            preview: "Finished checking PRs.",
          },
        ];
      }
      if (args[0] === "read") {
        return {
          bot: "Alpha Researcher",
          messages: [
            { key: "m1", role: "user", text: "Check latest PRs", at: "2026-12-21T21:59:00Z" },
            { key: "m2", role: "assistant", text: "Finished checking PRs.", at: "2026-12-21T22:00:00Z" },
          ],
        };
      }
      if (args[0] === "send") {
        sentCalls.push(args);
        return { bot: "Alpha Researcher", key: "m3" };
      }
      return {};
    },
  });

  const projs = await grokStore.listProjects();
  assert.equal(projs.length, 1);
  assert.equal(projs[0].name, "Alpha Researcher");
  assert.equal(projs[0].agentId, "grok-bot");

  const detail = await grokStore.getConversationDetail("grokbot_bot-alpha");
  assert.ok(detail);
  assert.equal(detail.messages.length, 2);
  assert.equal(detail.messages[1].text, "Finished checking PRs.");

  await grokStore.sendMessage({
    conversationId: "grokbot_bot-alpha",
    promptText: "Run tests next",
  });
  assert.equal(sentCalls.length, 1);
  assert.deepEqual(sentCalls[0], ["send", "bot-alpha", "Run tests next"]);

  // Also verify passive disk persistence reader when CDP port 9333 is closed
  const tmpGrokDir = fs.mkdtempSync(path.join(os.tmpdir(), "sauma-grokbot-disk-"));
  try {
    const acctPrefix = "sand.client.slice.account.grok%7Cuser_test";
    const rosterKey = encodeBase32Key(`${acctPrefix}.roster.last-roster`);
    const repKey = encodeBase32Key(`${acctPrefix}.transcript.replicas.bot-lynx`);
    fs.writeFileSync(
      path.join(tmpGrokDir, `${rosterKey}.blob`),
      JSON.stringify({
        schemaVersion: 4,
        value: {
          rows: [
            {
              id: "bot-lynx",
              name: "Lynx Ops",
              isGroup: false,
              isHiddenFromSidebar: false,
              isRemovedFromSidebar: false,
              lastActivityAt: 1796930514455,
              lastEntry: { kind: "text", text: "EXIT 0: deploy dry-run passed" },
            },
            {
              id: "bot-hidden",
              name: "Hidden Bot",
              isGroup: false,
              isHiddenFromSidebar: true,
            },
          ],
        },
      }),
      "utf8"
    );
    fs.writeFileSync(
      path.join(tmpGrokDir, `${repKey}.blob`),
      JSON.stringify({
        schemaVersion: 1,
        value: {
          entries: [
            {
              kind: "message",
              id: "t0u",
              role: "user",
              content: "Run deploy dry-run",
              timestampMs: 1796930500000,
            },
            {
              kind: "send-message",
              id: "t0s",
              message: { type: "text", content: "EXIT 0: deploy dry-run passed" },
              timestampMs: 1796930514455,
            },
          ],
        },
      }),
      "utf8"
    );

    const diskStore = new GrokbotStore({
      cdpCheck: async () => false,
      persistenceDir: tmpGrokDir,
    });
    const diskProjs = await diskStore.listProjects();
    assert.equal(diskProjs.length, 1);
    assert.equal(diskProjs[0].name, "Lynx Ops");

    const diskDetail = await diskStore.getConversationDetail("grokbot_bot-lynx");
    assert.ok(diskDetail);
    assert.equal(diskDetail.messages.length, 2);
    assert.equal(diskDetail.messages[0].role, "user");
    assert.equal(diskDetail.messages[1].text, "EXIT 0: deploy dry-run passed");
  } finally {
    fs.rmSync(tmpGrokDir, { recursive: true, force: true });
  }
});

test("redactSensitive masks bearer tokens, query tokens, and JSON secrets", () => {
  const redacted = redactSensitive(
    'Authorization: Bearer supersecret ?token=abc123 {"authToken":"xyz","csrfToken":"qqq"}'
  );
  assert.ok(!redacted.includes("supersecret"));
  assert.ok(!redacted.includes("abc123"));
  assert.ok(!redacted.includes("xyz"));
  assert.ok(!redacted.includes("qqq"));
});

test("QR encoder produces valid matrix, terminal art, and 24-bit BMP", () => {
  const payload = "sauma://pair?v=1&host=100.88.1.2&port=8787&code=K7M9P2X4&fp=1a2b3c4d5e6f7a8b";
  const matrix = encodeQrMatrix(payload);
  assert.ok(matrix.length >= 21 && matrix.length === matrix[0].length);
  const term = renderQrTerminal(payload);
  assert.ok(term.includes("\n") && term.includes("█"));
  const bmp = renderQrBmp(matrix, 6, 4);
  assert.equal(bmp.subarray(0, 2).toString("ascii"), "BM");
  assert.ok(bmp.length > 1000);
  const png = renderQrPng(matrix, 8, 4);
  assert.deepEqual(Array.from(png.subarray(0, 8)), [137, 80, 78, 71, 13, 10, 26, 10]);
  assert.ok(png.length > 200);
});

test("getLanAddresses prioritizes Tailscale over physical LAN over virtual adapters", () => {
  const addrs = getLanAddresses();
  assert.ok(Array.isArray(addrs));
  if (addrs.length >= 2) {
    const first = addrs[0];
    const last = addrs[addrs.length - 1];
    assert.ok(!(first.isVirtual && !last.isVirtual));
  }
});

test("Sauma Bridge HTTP API, QR pairing exchange, SQLite delta sync, ACP runner & optional LS", async (t) => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "sauma-bridge-test-"));
  const mockAgentPath = path.join(tmpDir, "mock-acp-agent.mjs");
  fs.writeFileSync(mockAgentPath, MOCK_ACP_SCRIPT, "utf8");

  const token = "test-secret-token-12345";
  const config = loadConfig({
    dataDir: tmpDir,
    host: "127.0.0.1",
    port: 0,
    authToken: token,
    serverFingerprint: "deadbeef01234567",
    machineName: "TEST-HOST",
  });

  const syncDb = await new SaumaSyncDB(config.syncDbPath).init();
  const pairingManager = new PairingManager(config, { maxFailedAttempts: 5 });
  const customAgents = [
    {
      id: "mock-acp",
      name: "Mock ACP Agent",
      command: process.execPath,
      args: [mockAgentPath],
      description: "Deterministic mock agent for testing",
    },
  ];
  const acpManager = new AcpManager({ syncDb, customAgents });
  const lsClient = new AntigravityLSClient();
  const attachmentStore = new AttachmentStore(config.attachmentsDir);
  const server = createBridgeServer({
    config,
    lsClient,
    attachmentStore,
    pairingManager,
    syncDb,
    customAgents,
    acpManager,
  });

  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(async () => {
    acpManager.shutdown();
    syncDb.close();
    await new Promise((resolve) => server.close(resolve));
    fs.rmSync(tmpDir, { recursive: true, force: true });
  });

  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}`;
  const authHeaders = { Authorization: `Bearer ${token}` };

  // 1. Unauthenticated /api/ping returns sauma-bridge identity & fingerprint
  const pingRes = await fetch(`${baseUrl}/api/ping`);
  assert.equal(pingRes.status, 200);
  const ping = await pingRes.json();
  assert.equal(ping.ok, true);
  assert.equal(ping.service, "sauma-bridge");
  assert.equal(ping.serverFingerprint, "deadbeef01234567");
  assert.equal(ping.machineName, "TEST-HOST");

  // 1b. Localhost pairing page and QR PNG endpoint
  const homeRes = await fetch(`${baseUrl}/`);
  assert.equal(homeRes.status, 200);
  assert.match(homeRes.headers.get("content-type") || "", /text\/html/);
  const homeHtml = await homeRes.text();
  assert.match(homeHtml, /Sauma Bridge/);
  assert.match(homeHtml, /\/pair\/qr\.png/);

  const qrPngRes = await fetch(`${baseUrl}/pair/qr.png`);
  assert.equal(qrPngRes.status, 200);
  assert.match(qrPngRes.headers.get("content-type") || "", /image\/png/);
  const qrPngBuf = Buffer.from(await qrPngRes.arrayBuffer());
  assert.deepEqual(Array.from(qrPngBuf.subarray(0, 8)), [137, 80, 78, 71, 13, 10, 26, 10]);

  const pairInfoRes = await fetch(`${baseUrl}/pair/info`);
  assert.equal(pairInfoRes.status, 200);
  const pairInfo = await pairInfoRes.json();
  assert.equal(pairInfo.ok, true);
  assert.equal(pairInfo.authToken, undefined);
  assert.match(pairInfo.pairingUri, /^sauma:\/\/pair\?v=1&/);

  const cliFallback = await execFileAsync(
    process.execPath,
    [path.resolve("server/src/index.mjs"), "--port", String(port)],
    { timeout: 10000, env: { ...process.env, SAUMA_DATA_DIR: tmpDir } }
  );
  assert.match(cliFallback.stdout, /already running/);
  assert.match(cliFallback.stdout, /sauma:\/\/pair\?/);
  assert.ok(cliFallback.stdout.includes("█"));

  const qrFlagFallback = await execFileAsync(
    process.execPath,
    [path.resolve("server/src/index.mjs"), "-generate-qr", "--port", String(port)],
    { timeout: 10000, env: { ...process.env, SAUMA_DATA_DIR: tmpDir } }
  );
  assert.match(qrFlagFallback.stdout, /already running/);
  assert.match(qrFlagFallback.stdout, /sauma:\/\/pair\?/);
  assert.ok(qrFlagFallback.stdout.includes("█"));

  // 2. Protected route rejects missing token
  const unauthRes = await fetch(`${baseUrl}/api/status`);
  assert.equal(unauthRes.status, 401);

  // 3. QR pairing exchange: wrong fingerprint rejected, valid code succeeds, brute-force rotates code
  const pairingRes = await fetch(`${baseUrl}/api/pairing`, { headers: authHeaders });
  assert.equal(pairingRes.status, 200);
  const pairing = await pairingRes.json();
  assert.match(pairing.pairingUri, /^sauma:\/\/pair\?v=1&/);
  assert.ok(pairing.qrTerminal.includes("█"));

  const badFpRes = await fetch(`${baseUrl}/api/pair/exchange`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ code: pairing.pairingCode, expectedFp: "0000000000000000" }),
  });
  assert.equal(badFpRes.status, 403);

  const okPairRes = await fetch(`${baseUrl}/api/pair/exchange`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      code: pairing.pairingCode,
      expectedFp: "deadbeef01234567",
      deviceName: "Test iPhone",
    }),
  });
  assert.equal(okPairRes.status, 200);
  const okPair = await okPairRes.json();
  assert.equal(okPair.authToken, token);

  // Exhaust 5 bad attempts -> code rotates automatically
  const oldCode = pairing.pairingCode;
  for (let i = 0; i < 5; i++) {
    const failRes = await fetch(`${baseUrl}/api/pair/exchange`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ code: "ZZZZZZZZ" }),
    });
    assert.equal(failRes.status, 401);
  }
  const rotatedRes = await fetch(`${baseUrl}/api/pair/exchange`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ code: oldCode }),
  });
  assert.equal(rotatedRes.status, 401);

  // 4. GET /api/agents detects standard + mock ACP agent
  const agentsRes = await fetch(`${baseUrl}/api/agents`, { headers: authHeaders });
  assert.equal(agentsRes.status, 200);
  const agentsJson = await agentsRes.json();
  assert.ok(agentsJson.agents.some((a) => a.id === "mock-acp" && a.installed));
  assert.ok(agentsJson.agents.some((a) => a.id === "claude-code"));
  assert.ok(agentsJson.agents.some((a) => a.id === "github-copilot"));
  assert.ok(agentsJson.agents.some((a) => a.id === "grok-bot"));
  assert.ok(agentsJson.agents.some((a) => a.id === "codex"));

  // 5. Full ACP JSON-RPC 2.0 stdio session + SQLite delta sync events + SSE
  const createAcpRes = await fetch(`${baseUrl}/api/conversations`, {
    method: "POST",
    headers: { ...authHeaders, "Content-Type": "application/json" },
    body: JSON.stringify({
      agentId: "mock-acp",
      title: "ACP Test Session",
      prompt: "ping-acp",
    }),
  });
  assert.equal(createAcpRes.status, 201);
  const { conversation: acpConv } = await createAcpRes.json();
  assert.ok(acpConv.id.startsWith("acp_"));
  assert.equal(acpConv.metadata.agentId, "mock-acp");

  // Wait for async mock ACP turn to finish streaming into SQLite
  let acpDetail = null;
  for (let attempt = 0; attempt < 40; attempt++) {
    const r = await fetch(`${baseUrl}/api/conversations/${acpConv.id}`, { headers: authHeaders });
    assert.equal(r.status, 200);
    acpDetail = await r.json();
    if (
      acpDetail.messages.length >= 2 &&
      acpDetail.messages[1].text.includes("Echo: ping-acp") &&
      acpDetail.messages[1].isComplete
    ) {
      break;
    }
    await new Promise((r2) => setTimeout(r2, 50));
  }
  assert.ok(acpDetail && acpDetail.messages.length >= 2);
  assert.match(acpDetail.messages[1].text, /Hello from mock ACP! Echo: ping-acp/);
  assert.match(acpDetail.messages[1].thinking, /Thinking about request/);
  assert.equal(acpDetail.messages[1].toolCalls.length, 1);
  assert.equal(acpDetail.messages[1].toolCalls[0].name, "read_file");
  assert.ok(acpDetail.seq >= 1);
  assert.ok(typeof acpDetail.lastActivityAt === "string" && acpDetail.lastActivityAt.length > 0);

  // Cancel endpoint stops a hanging ACP turn cleanly and marks desktop conversations accordingly
  const hangRes = await fetch(`${baseUrl}/api/conversations`, {
    method: "POST",
    headers: { ...authHeaders, "Content-Type": "application/json" },
    body: JSON.stringify({
      agentId: "mock-acp",
      title: "ACP Hang Session",
      prompt: "hang-forever",
    }),
  });
  assert.equal(hangRes.status, 201);
  const { conversation: hangConv } = await hangRes.json();
  await new Promise((r2) => setTimeout(r2, 150));

  const cancelAcpRes = await fetch(`${baseUrl}/api/conversations/${hangConv.id}/cancel`, {
    method: "POST",
    headers: authHeaders,
  });
  assert.equal(cancelAcpRes.status, 200);
  const cancelAcpJson = await cancelAcpRes.json();
  assert.equal(cancelAcpJson.ok, true);
  assert.equal(cancelAcpJson.cancelled, true);

  const afterCancelRes = await fetch(`${baseUrl}/api/conversations/${hangConv.id}`, {
    headers: authHeaders,
  });
  const afterCancel = await afterCancelRes.json();
  assert.equal(afterCancel.conversation.state.runState, "RUN_STATE_IDLE");
  assert.match(afterCancel.messages[afterCancel.messages.length - 1].text, /Stopped from Sauma/);
  await fetch(`${baseUrl}/api/conversations/${hangConv.id}`, {
    method: "DELETE",
    headers: authHeaders,
  });

  const cancelDesktopRes = await fetch(`${baseUrl}/api/conversations/desktop-conv-1/cancel`, {
    method: "POST",
    headers: authHeaders,
  });
  assert.equal(cancelDesktopRes.status, 200);
  const cancelDesktopJson = await cancelDesktopRes.json();
  assert.equal(cancelDesktopJson.ok, true);
  assert.equal(cancelDesktopJson.desktopManaged, true);

  // Delta sync afterSeq=0 returns events; afterSeq=latestSeq returns empty
  const evRes = await fetch(`${baseUrl}/api/conversations/${acpConv.id}/events?afterSeq=0`, {
    headers: authHeaders,
  });
  assert.equal(evRes.status, 200);
  const evJson = await evRes.json();
  assert.ok(evJson.events.length >= 3);
  assert.equal(evJson.latestSeq, evJson.events[evJson.events.length - 1].seq);

  const emptyEvRes = await fetch(
    `${baseUrl}/api/conversations/${acpConv.id}/events?afterSeq=${evJson.latestSeq}`,
    { headers: authHeaders }
  );
  const emptyEvJson = await emptyEvRes.json();
  assert.equal(emptyEvJson.events.length, 0);

  // Attachment JSON base64 upload + GET round-trip
  const pngBytes = Buffer.from(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
    "base64"
  );
  const upRes = await fetch(`${baseUrl}/api/attachments`, {
    method: "POST",
    headers: { ...authHeaders, "Content-Type": "application/json" },
    body: JSON.stringify({
      filename: "tiny.png",
      mimeType: "image/png",
      dataBase64: pngBytes.toString("base64"),
    }),
  });
  assert.equal(upRes.status, 201);
  const { attachment } = await upRes.json();
  const dlRes = await fetch(`${baseUrl}/api/attachments/${attachment.id}`, { headers: authHeaders });
  assert.equal(dlRes.status, 200);
  assert.deepEqual(Buffer.from(await dlRes.arrayBuffer()), pngBytes);

  // Raw binary upload round-trip
  const textPayload = Buffer.from("hello from Sauma iPhone!", "utf8");
  const rawUpRes = await fetch(`${baseUrl}/api/attachments/raw`, {
    method: "POST",
    headers: {
      ...authHeaders,
      "Content-Type": "text/plain",
      "X-Filename": encodeURIComponent("note from phone.txt"),
    },
    body: textPayload,
  });
  assert.equal(rawUpRes.status, 201);
  const { attachment: rawAtt } = await rawUpRes.json();
  assert.equal(rawAtt.filename, "note from phone.txt");

  // Delete ACP session
  const delAcpRes = await fetch(`${baseUrl}/api/conversations/${acpConv.id}`, {
    method: "DELETE",
    headers: authHeaders,
  });
  assert.equal(delAcpRes.status, 200);

  // 6. Optional live Antigravity LS integration checks
  let lsAvailable = false;
  try {
    await lsClient.discover();
    lsAvailable = true;
  } catch {
    lsAvailable = false;
  }
  if (!lsAvailable) {
    return;
  }

  const statusRes = await fetch(`${baseUrl}/api/status`, { headers: authHeaders });
  assert.equal(statusRes.status, 200);
  const status = await statusRes.json();
  assert.equal(status.ok, true);
  assert.equal(status.lsConnected, true);
  assert.ok(status.projectCount >= 1);

  const projectsRes = await fetch(`${baseUrl}/api/projects`, { headers: authHeaders });
  const { projects } = await projectsRes.json();
  assert.ok(Array.isArray(projects) && projects.length >= 1);

  const convsRes = await fetch(`${baseUrl}/api/conversations?pageSize=10`, { headers: authHeaders });
  const { conversations } = await convsRes.json();
  assert.ok(Array.isArray(conversations) && conversations.length >= 1);
  const activeConvId = conversations[0].id;

  const controller = new AbortController();
  const sseRes = await fetch(`${baseUrl}/api/conversations/${activeConvId}/stream`, {
    headers: authHeaders,
    signal: controller.signal,
  });
  assert.equal(sseRes.status, 200);
  const reader = sseRes.body.getReader();
  const decoder = new TextDecoder();
  let sseText = "";
  while (!sseText.includes("\n\n")) {
    const { value, done } = await reader.read();
    if (done) break;
    sseText += decoder.decode(value, { stream: true });
  }
  controller.abort();
  assert.match(sseText, /event: snapshot/);
  const dataLine = sseText.split("\n").find((l) => l.startsWith("data: "));
  assert.ok(dataLine);
  const snapshot = JSON.parse(dataLine.slice(6));
  assert.equal(snapshot.conversation.id, activeConvId);
  assert.equal(typeof snapshot.seq, "number");
});

test("tailscale status parsing and pairing host selection", async () => {
  const ts = await import("../src/tailscale.mjs");
  const parsed = ts.parseTailscaleStatus({
    Self: { TailscaleIPs: ["fd7a:115c::1", "100.82.225.111"], DNSName: "whitebox.tail23fcad.ts.net.", Online: true },
  });
  assert.equal(parsed.ipv4, "100.82.225.111");
  assert.equal(parsed.dnsName, "whitebox.tail23fcad.ts.net");
  assert.equal(ts.parseTailscaleStatus({}), null);

  const hosts = ts.buildPairingHosts(
    [
      { address: "100.82.225.111", isTailscale: true, interface: "Tailscale" },
      { address: "192.168.10.123", isTailscale: false, interface: "Ethernet" },
    ],
    parsed,
  );
  assert.equal(hosts.primary, "192.168.10.123");
  assert.deepEqual(hosts.alternates, ["whitebox.tail23fcad.ts.net", "100.82.225.111"]);

  const onlyTs = ts.buildPairingHosts([], parsed);
  assert.equal(onlyTs.primary, "whitebox.tail23fcad.ts.net");
});

test("legacy bridge data migrates once and never overwrites the target", async () => {
  const { migrateLegacyDataDir, defaultDataDir } = await import("../src/config.mjs");
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "sauma-migrate-"));
  const legacy = path.join(root, "legacy");
  const target = path.join(root, "target");
  fs.mkdirSync(path.join(legacy, "attachments"), { recursive: true });
  fs.writeFileSync(path.join(legacy, "bridge-config.json"), '{"authToken":"old"}');
  fs.writeFileSync(path.join(legacy, "sauma-sync.sqlite"), "db");
  fs.writeFileSync(path.join(legacy, "attachments", "a.txt"), "x");

  const copied = migrateLegacyDataDir(legacy, target);
  assert.ok(copied.includes("bridge-config.json"));
  assert.equal(fs.readFileSync(path.join(target, "bridge-config.json"), "utf8"), '{"authToken":"old"}');
  assert.ok(fs.existsSync(path.join(target, "attachments", "a.txt")));

  // Second run is a no-op, and an existing target config is kept.
  fs.writeFileSync(path.join(target, "bridge-config.json"), '{"authToken":"new"}');
  assert.deepEqual(migrateLegacyDataDir(legacy, target), []);
  assert.equal(fs.readFileSync(path.join(target, "bridge-config.json"), "utf8"), '{"authToken":"new"}');

  assert.ok(path.isAbsolute(defaultDataDir()));
  assert.ok(!defaultDataDir().includes("_npx"));
  fs.rmSync(root, { recursive: true, force: true });
});

test("link-local 169.254.x is never treated as a Tailscale address", async () => {
  const { isTailscaleIPv4 } = await import("../src/config.mjs");
  assert.equal(isTailscaleIPv4("169.254.83.107"), false);
  assert.equal(isTailscaleIPv4("100.82.225.111"), true);
  assert.equal(isTailscaleIPv4("192.168.10.123"), false);
});
