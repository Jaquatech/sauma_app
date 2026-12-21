import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { guessMimeType } from "./attachments.mjs";

const SAFE_CONV_ID_RE = /^[A-Za-z0-9_-]+$/;

const ATTACHED_FILE_RE =
  /\[Attached File:\s*([^|]+?)\s*\|\s*id=([a-f0-9-]+)\s*\|\s*mime=([^|]+?)\s*\|\s*size=(\d+)(?:\s*\|\s*path=([^\]]+))?\]/gi;

const SAUMA_MOBILE_RE =
  /\[SAUMA_USER_MESSAGE_START\]\n?([\s\S]*?)\n?\[SAUMA_USER_MESSAGE_END\]/;

function getDefaultBrainDir() {
  return path.join(os.homedir(), ".gemini", "antigravity", "brain");
}

function summarizeToolArgs(name, args) {
  if (!args || typeof args !== "object") return name;
  const unquote = (val) => {
    if (typeof val !== "string") return String(val ?? "");
    const trimmed = val.trim();
    if (trimmed.startsWith('"') && trimmed.endsWith('"')) {
      try {
        return JSON.parse(trimmed);
      } catch {
        return trimmed.slice(1, -1);
      }
    }
    return trimmed;
  };
  if (args.toolSummary) return unquote(args.toolSummary);
  if (args.focus) return unquote(args.focus);
  if (args.Path) return path.basename(unquote(args.Path).replace(/\\/g, "/"));
  if (args.query) return unquote(args.query);
  if (args.CommandLine) {
    const cmd = unquote(args.CommandLine);
    return cmd.length > 60 ? cmd.slice(0, 57) + "..." : cmd;
  }
  return name;
}

export function extractUserContent(rawContent) {
  let text = String(rawContent || "");
  const reqMatch = text.match(/<USER_REQUEST>\s*([\s\S]*?)\s*<\/USER_REQUEST>/i);
  if (reqMatch) {
    text = reqMatch[1];
  } else {
    text = text
      .replace(/<ADDITIONAL_METADATA>[\s\S]*?<\/ADDITIONAL_METADATA>/gi, "")
      .replace(/<USER_SETTINGS_CHANGE>[\s\S]*?<\/USER_SETTINGS_CHANGE>/gi, "");
  }

  const attachments = [];
  let match;
  ATTACHED_FILE_RE.lastIndex = 0;
  while ((match = ATTACHED_FILE_RE.exec(text)) !== null) {
    attachments.push({
      id: match[2].trim(),
      filename: match[1].trim(),
      mimeType: match[3].trim(),
      sizeBytes: Number(match[4]) || 0,
    });
  }

  if (attachments.length > 0) {
    text = text
      .replace(ATTACHED_FILE_RE, "")
      .replace(/\(Use read_file on the attached file path\(s\) above to view or inspect them\.\)/gi, "");
  }

  return {
    text: text.replace(/\n{3,}/g, "\n\n").trim(),
    attachments,
  };
}

export function resolveTranscriptPath(conversationId, brainRoot = getDefaultBrainDir()) {
  if (!conversationId || !SAFE_CONV_ID_RE.test(String(conversationId))) {
    return null;
  }
  const logsDir = path.join(brainRoot, conversationId, ".system_generated", "logs");
  const fullPath = path.join(logsDir, "transcript_full.jsonl");
  if (fs.existsSync(fullPath)) return fullPath;
  const compactPath = path.join(logsDir, "transcript.jsonl");
  if (fs.existsSync(compactPath)) return compactPath;
  return null;
}

export function parseTranscriptText(rawText) {
  const lines = String(rawText || "").split(/\r?\n/);
  const messages = [];
  let pendingModel = null;

  const flushModel = () => {
    if (!pendingModel) return;
    const combinedText = pendingModel.contentParts.join("\n\n").trim();
    const combinedThinking = pendingModel.thinkingParts.join("\n\n").trim();
    if (!combinedText && !combinedThinking && pendingModel.toolCalls.length === 0) {
      pendingModel = null;
      return;
    }
    messages.push({
      id: `step-${pendingModel.stepIndex}`,
      stepIndex: pendingModel.stepIndex,
      role: "assistant",
      text: combinedText,
      attachments: [],
      thinking: combinedThinking || null,
      toolCalls: pendingModel.toolCalls,
      model: pendingModel.model || null,
      createdAt: pendingModel.createdAt || null,
      isComplete: Boolean(combinedText),
    });
    pendingModel = null;
  };

  for (const line of lines) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    let entry;
    try {
      entry = JSON.parse(trimmed);
    } catch {
      // Ignore incomplete trailing line while agent is actively writing
      continue;
    }
    if (!entry || typeof entry !== "object") continue;

    if (entry.type === "SYSTEM_MESSAGE" && typeof entry.content === "string") {
      const saumaMatch = entry.content.match(SAUMA_MOBILE_RE);
      if (saumaMatch) {
        flushModel();
        const { text, attachments } = extractUserContent(saumaMatch[1]);
        messages.push({
          id: `step-${entry.step_index ?? messages.length}`,
          stepIndex: Number(entry.step_index ?? messages.length),
          role: "user",
          text,
          attachments,
          thinking: null,
          toolCalls: [],
          model: null,
          createdAt: entry.created_at || null,
          isComplete: true,
        });
        continue;
      }
    }

    if (entry.type === "USER_INPUT" && entry.source === "USER_EXPLICIT") {
      flushModel();
      const { text, attachments } = extractUserContent(entry.content);
      messages.push({
        id: `step-${entry.step_index ?? messages.length}`,
        stepIndex: Number(entry.step_index ?? messages.length),
        role: "user",
        text,
        attachments,
        thinking: null,
        toolCalls: [],
        model: null,
        createdAt: entry.created_at || null,
        isComplete: true,
      });
      continue;
    }

    const isModelResponse =
      entry.source === "MODEL" &&
      entry.type !== "GENERIC" &&
      (entry.type === "PLANNER_RESPONSE" ||
        entry.type === "EXECUTOR_RESPONSE" ||
        Boolean(entry.content) ||
        Boolean(entry.thinking) ||
        (Array.isArray(entry.tool_calls) && entry.tool_calls.length > 0));

    if (isModelResponse) {
      if (!pendingModel) {
        pendingModel = {
          stepIndex: Number(entry.step_index ?? messages.length),
          contentParts: [],
          thinkingParts: [],
          toolCalls: [],
          model: entry.model || null,
          createdAt: entry.created_at || null,
        };
      }
      if (entry.model) pendingModel.model = entry.model;
      if (entry.created_at) pendingModel.createdAt = entry.created_at;

      if (typeof entry.thinking === "string" && entry.thinking.trim()) {
        pendingModel.thinkingParts.push(entry.thinking.trim());
      }
      if (Array.isArray(entry.tool_calls)) {
        for (const call of entry.tool_calls) {
          if (!call || !call.name) continue;
          pendingModel.toolCalls.push({
            id: `${entry.step_index ?? 0}-${pendingModel.toolCalls.length}`,
            name: String(call.name),
            summary: summarizeToolArgs(String(call.name), call.args),
          });
        }
      }
      if (typeof entry.content === "string" && entry.content.trim()) {
        pendingModel.contentParts.push(entry.content.trim());
      }
    }
  }

  flushModel();
  return messages;
}

export function parseTranscript(conversationId, brainRoot = getDefaultBrainDir()) {
  const transcriptPath = resolveTranscriptPath(conversationId, brainRoot);
  if (!transcriptPath) return [];
  try {
    const raw = fs.readFileSync(transcriptPath, "utf8");
    return parseTranscriptText(raw);
  } catch {
    return [];
  }
}

export function getTranscriptFingerprint(conversationId, brainRoot = getDefaultBrainDir()) {
  const transcriptPath = resolveTranscriptPath(conversationId, brainRoot);
  if (!transcriptPath) return "none";
  try {
    const stat = fs.statSync(transcriptPath);
    return `${path.basename(transcriptPath)}:${stat.size}:${Math.floor(stat.mtimeMs)}`;
  } catch {
    return "none";
  }
}

const EXCLUDED_BRAIN_ENTRIES = new Set([
  ".system_generated",
  "scratch",
  "browser_sandbox",
]);

export function listArtifacts(conversationId, brainRoot = getDefaultBrainDir()) {
  if (!conversationId || !SAFE_CONV_ID_RE.test(String(conversationId))) {
    return [];
  }
  const dir = path.join(brainRoot, conversationId);
  if (!fs.existsSync(dir)) return [];
  const artifacts = [];
  for (const name of fs.readdirSync(dir)) {
    if (name.startsWith(".") || EXCLUDED_BRAIN_ENTRIES.has(name)) continue;
    const fullPath = path.join(dir, name);
    try {
      const stat = fs.statSync(fullPath);
      if (!stat.isFile()) continue;
      artifacts.push({
        name,
        sizeBytes: stat.size,
        updatedAt: stat.mtime.toISOString(),
        mimeType: guessMimeType(name),
      });
    } catch {
      // Skip unreadable entry
    }
  }
  artifacts.sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
  return artifacts;
}

export function getArtifactFile(conversationId, name, brainRoot = getDefaultBrainDir()) {
  if (!conversationId || !SAFE_CONV_ID_RE.test(String(conversationId))) {
    return null;
  }
  const baseName = path.basename(String(name || ""));
  if (!baseName || baseName.startsWith(".") || EXCLUDED_BRAIN_ENTRIES.has(baseName)) {
    return null;
  }
  const dir = path.resolve(brainRoot, conversationId);
  const fullPath = path.resolve(dir, baseName);
  if (!fullPath.startsWith(dir + path.sep) || !fs.existsSync(fullPath)) {
    return null;
  }
  try {
    const stat = fs.statSync(fullPath);
    if (!stat.isFile()) return null;
    return {
      name: baseName,
      fullPath,
      mimeType: guessMimeType(baseName),
      sizeBytes: stat.size,
    };
  } catch {
    return null;
  }
}
