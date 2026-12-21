import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { loadConfig } from "../src/config.mjs";
import { AntigravityLSClient } from "../src/lsClient.mjs";
import { AttachmentStore } from "../src/attachments.mjs";
import { parseTranscriptText } from "../src/transcriptParser.mjs";
import { redactSensitive } from "../src/diagnostics.mjs";
import { createBridgeServer } from "../src/httpServer.mjs";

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

test("redactSensitive masks bearer tokens, query tokens, and JSON secrets", () => {
  const redacted = redactSensitive(
    'Authorization: Bearer supersecret ?token=abc123 {"authToken":"xyz","csrfToken":"qqq"}'
  );
  assert.ok(!redacted.includes("supersecret"));
  assert.ok(!redacted.includes("abc123"));
  assert.ok(!redacted.includes("xyz"));
  assert.ok(!redacted.includes("qqq"));
});

test("Bridge HTTP API core & optional live Antigravity LS integration", async (t) => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "ag-bridge-test-"));
  t.after(() => fs.rmSync(tmpDir, { recursive: true, force: true }));

  const token = "test-secret-token-12345";
  const config = loadConfig({
    dataDir: tmpDir,
    host: "127.0.0.1",
    port: 0,
    authToken: token,
    machineName: "TEST-HOST",
  });
  const lsClient = new AntigravityLSClient();
  const attachmentStore = new AttachmentStore(config.attachmentsDir);
  const server = createBridgeServer({ config, lsClient, attachmentStore });

  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => new Promise((resolve) => server.close(resolve)));

  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}`;
  const authHeaders = { Authorization: `Bearer ${token}` };

  // 1. Unauthenticated /api/ping succeeds
  const pingRes = await fetch(`${baseUrl}/api/ping`);
  assert.equal(pingRes.status, 200);
  const ping = await pingRes.json();
  assert.equal(ping.ok, true);
  assert.equal(ping.machineName, "TEST-HOST");

  // 2. Protected route rejects missing token
  const unauthRes = await fetch(`${baseUrl}/api/status`);
  assert.equal(unauthRes.status, 401);

  // 3. Attachment JSON base64 upload + GET round-trip (works without live LS)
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
  assert.equal(attachment.filename, "tiny.png");
  assert.equal(attachment.sizeBytes, pngBytes.length);

  const dlRes = await fetch(`${baseUrl}/api/attachments/${attachment.id}`, {
    headers: authHeaders,
  });
  assert.equal(dlRes.status, 200);
  const dlBytes = Buffer.from(await dlRes.arrayBuffer());
  assert.deepEqual(dlBytes, pngBytes);

  // 4. Raw binary upload round-trip
  const textPayload = Buffer.from("hello from iPhone attachment!", "utf8");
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

  // 5. Optional live LS integration checks (skipped cleanly on headless CI)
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
  assert.equal(projectsRes.status, 200);
  const { projects } = await projectsRes.json();
  assert.ok(Array.isArray(projects) && projects.length >= 1);
  assert.ok(projects.every((p) => p.id && p.name && !p.isSidecar));

  const convsRes = await fetch(`${baseUrl}/api/conversations?pageSize=10`, {
    headers: authHeaders,
  });
  assert.equal(convsRes.status, 200);
  const { conversations } = await convsRes.json();
  assert.ok(Array.isArray(conversations) && conversations.length >= 1);
  const activeConvId = conversations[0].id;

  const detailRes = await fetch(`${baseUrl}/api/conversations/${activeConvId}`, {
    headers: authHeaders,
  });
  assert.equal(detailRes.status, 200);
  const detail = await detailRes.json();
  assert.equal(detail.conversation.id, activeConvId);

  const controller = new AbortController();
  const sseRes = await fetch(`${baseUrl}/api/conversations/${activeConvId}/stream`, {
    headers: authHeaders,
    signal: controller.signal,
  });
  assert.equal(sseRes.status, 200);
  assert.match(sseRes.headers.get("content-type") || "", /text\/event-stream/);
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

  // Workspace files, path traversal protection, git diff, and shell exec
  const targetProject = projects.find((p) => p.folders && p.folders.length > 0 && fs.existsSync(p.folders[0]));
  assert.ok(targetProject);

  const filesRes = await fetch(`${baseUrl}/api/projects/${targetProject.id}/files`, { headers: authHeaders });
  assert.equal(filesRes.status, 200);

  const traversalRes = await fetch(
    `${baseUrl}/api/projects/${targetProject.id}/files?path=${encodeURIComponent("../../Windows")}`,
    { headers: authHeaders }
  );
  assert.equal(traversalRes.status, 403);

  const diffRes = await fetch(`${baseUrl}/api/projects/${targetProject.id}/diff`, { headers: authHeaders });
  assert.equal(diffRes.status, 200);

  const execRes = await fetch(`${baseUrl}/api/projects/${targetProject.id}/exec`, {
    method: "POST",
    headers: { ...authHeaders, "Content-Type": "application/json" },
    body: JSON.stringify({ command: "Write-Output 'hello-parity'" }),
  });
  assert.equal(execRes.status, 200);
  const execJson = await execRes.json();
  assert.equal(execJson.exitCode, 0);
  assert.match(execJson.stdout, /hello-parity/);

  const diagRes = await fetch(`${baseUrl}/api/diagnostics`, { headers: authHeaders });
  assert.equal(diagRes.status, 200);
  const diag = await diagRes.json();
  assert.equal(diag.system.lsConnected, true);
  assert.ok(diag.logs.length >= 1);
  assert.ok(diag.commands.length >= 1);

  const instRes = await fetch(`${baseUrl}/api/instances`, { headers: authHeaders });
  assert.equal(instRes.status, 200);
  const { instances } = await instRes.json();
  assert.ok(Array.isArray(instances) && instances.length >= 1);

  const hsRes = await fetch(`${baseUrl}/api/host-settings`, { headers: authHeaders });
  assert.equal(hsRes.status, 200);
  const hsText = await hsRes.text();
  assert.ok(!hsText.includes(token));
  assert.ok(!hsText.includes("csrfToken"));
  const hs = JSON.parse(hsText);
  assert.equal(hs.machineName, "TEST-HOST");
  assert.ok(Array.isArray(hs.projects) && hs.projects.length >= 1);
});
