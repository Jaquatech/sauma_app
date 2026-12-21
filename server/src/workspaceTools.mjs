import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { execFile } from "node:child_process";

const MAX_DIR_ENTRIES = 300;
const MAX_READ_BYTES = 512 * 1024; // 512 KB
const MAX_DIFF_BYTES = 256 * 1024; // 256 KB
const MAX_EXEC_OUTPUT_BYTES = 128 * 1024; // 128 KB

function httpError(statusCode, message) {
  const err = new Error(message);
  err.statusCode = statusCode;
  return err;
}

export function resolveProjectFolder(lsClient, projectId, folderIndex = 0, extraProjects = []) {
  const projects = [...lsClient.listProjects({ includeSidecars: false }), ...extraProjects];
  const project = projects.find((p) => p.id === projectId);
  if (!project) {
    throw httpError(404, `Project not found: ${projectId}`);
  }
  const idx = Math.max(0, Number(folderIndex) || 0);
  const folder = project.folders?.[idx];
  if (!folder) {
    throw httpError(404, `Project folder index ${idx} not found for ${project.name}`);
  }
  if (!fs.existsSync(folder)) {
    throw httpError(404, `Project folder does not exist on disk: ${folder}`);
  }
  return fs.realpathSync(folder);
}

export function resolveSafeChildPath(rootRealPath, relativePath = "") {
  const rootNorm = path.resolve(rootRealPath);
  const relClean = String(relativePath || "").replace(/\\/g, "/").replace(/^\/+/, "");
  const candidate = path.resolve(rootNorm, relClean);

  const rootWithSep = rootNorm.endsWith(path.sep) ? rootNorm : rootNorm + path.sep;
  if (candidate !== rootNorm && !candidate.startsWith(rootWithSep)) {
    throw httpError(403, "Path escapes project workspace");
  }

  if (fs.existsSync(candidate)) {
    const realCandidate = fs.realpathSync(candidate);
    if (realCandidate !== rootNorm && !realCandidate.startsWith(rootWithSep)) {
      throw httpError(403, "Resolved path escapes project workspace");
    }
    return { absPath: realCandidate, relativePath: path.relative(rootNorm, realCandidate).replace(/\\/g, "/") };
  }

  return { absPath: candidate, relativePath: path.relative(rootNorm, candidate).replace(/\\/g, "/") };
}

export function listProjectFiles(rootRealPath, relativePath = "") {
  const { absPath, relativePath: cleanRelPath } = resolveSafeChildPath(rootRealPath, relativePath);
  if (!fs.existsSync(absPath)) {
    throw httpError(404, `Directory not found: ${cleanRelPath || "/"}`);
  }
  const stat = fs.statSync(absPath);
  if (!stat.isDirectory()) {
    throw httpError(400, `Path is not a directory: ${cleanRelPath}`);
  }

  const dirents = fs.readdirSync(absPath, { withFileTypes: true });
  const entries = [];
  for (const d of dirents) {
    if (d.name === ".DS_Store") continue;
    const childPath = path.join(absPath, d.name);
    let sizeBytes = 0;
    let updatedAt = new Date().toISOString();
    try {
      const s = fs.statSync(childPath);
      sizeBytes = d.isDirectory() ? 0 : s.size;
      updatedAt = s.mtime.toISOString();
    } catch {
      continue;
    }
    const childRel = cleanRelPath ? `${cleanRelPath}/${d.name}` : d.name;
    entries.push({
      name: d.name,
      relativePath: childRel,
      isDirectory: d.isDirectory(),
      sizeBytes,
      updatedAt,
      ext: d.isDirectory() ? "" : path.extname(d.name).toLowerCase(),
    });
  }

  entries.sort((a, b) => {
    if (a.isDirectory !== b.isDirectory) return a.isDirectory ? -1 : 1;
    return a.name.localeCompare(b.name, undefined, { sensitivity: "base" });
  });

  return {
    rootPath: rootRealPath,
    currentPath: cleanRelPath,
    entries: entries.slice(0, MAX_DIR_ENTRIES),
  };
}

export function readProjectFile(rootRealPath, relativePath = "") {
  if (!relativePath || !String(relativePath).trim()) {
    throw httpError(400, "Query parameter 'path' is required");
  }
  const { absPath, relativePath: cleanRelPath } = resolveSafeChildPath(rootRealPath, relativePath);
  if (!fs.existsSync(absPath)) {
    throw httpError(404, `File not found: ${cleanRelPath}`);
  }
  const stat = fs.statSync(absPath);
  if (!stat.isFile()) {
    throw httpError(400, `Path is not a file: ${cleanRelPath}`);
  }

  const readLength = Math.min(stat.size, MAX_READ_BYTES);
  const buffer = Buffer.alloc(readLength);
  const fd = fs.openSync(absPath, "r");
  try {
    fs.readSync(fd, buffer, 0, readLength, 0);
  } finally {
    fs.closeSync(fd);
  }

  const sample = buffer.subarray(0, Math.min(buffer.length, 8192));
  const isBinary = sample.includes(0);

  return {
    name: path.basename(absPath),
    relativePath: cleanRelPath,
    sizeBytes: stat.size,
    isBinary,
    truncated: stat.size > MAX_READ_BYTES,
    content: isBinary ? "" : buffer.toString("utf8"),
  };
}

function runCommandAsync(exe, args, options) {
  return new Promise((resolve) => {
    execFile(exe, args, options, (err, stdout, stderr) => {
      const exitCode = err ? (typeof err.code === "number" ? err.code : 1) : 0;
      resolve({
        exitCode,
        stdout: stdout?.toString() || "",
        stderr: stderr?.toString() || "",
        error: err || null,
      });
    });
  });
}

export async function getProjectGitDiff(rootRealPath) {
  const gitOpts = {
    cwd: rootRealPath,
    timeout: 10000,
    maxBuffer: 2 * 1024 * 1024,
    windowsHide: true,
  };

  const statusRes = await runCommandAsync("git", ["status", "--porcelain"], gitOpts);
  if (statusRes.exitCode !== 0 && /not a git repository/i.test(statusRes.stderr)) {
    return {
      isGitRepo: false,
      branch: null,
      files: [],
      rawDiff: "",
      totalAdded: 0,
      totalRemoved: 0,
    };
  }
  if (statusRes.exitCode === 128) {
    return {
      isGitRepo: false,
      branch: null,
      files: [],
      rawDiff: "",
      totalAdded: 0,
      totalRemoved: 0,
    };
  }

  const [branchRes, numstatRes, diffRes] = await Promise.all([
    runCommandAsync("git", ["rev-parse", "--abbrev-ref", "HEAD"], gitOpts),
    runCommandAsync("git", ["diff", "--numstat", "HEAD"], gitOpts),
    runCommandAsync("git", ["diff", "HEAD", "--no-color"], gitOpts),
  ]);

  const branch = branchRes.exitCode === 0 ? branchRes.stdout.trim() || null : null;

  const statusMap = new Map();
  for (const line of statusRes.stdout.split(/\r?\n/)) {
    if (!line || line.length < 4) continue;
    const status = line.slice(0, 2).trim() || "M";
    const filePath = line.slice(3).trim();
    if (filePath) statusMap.set(filePath, status);
  }

  const statsMap = new Map();
  let totalAdded = 0;
  let totalRemoved = 0;
  if (numstatRes.exitCode === 0) {
    for (const line of numstatRes.stdout.split(/\r?\n/)) {
      if (!line.trim()) continue;
      const parts = line.split("\t");
      if (parts.length < 3) continue;
      const added = parts[0] === "-" ? 0 : Number(parts[0]) || 0;
      const removed = parts[1] === "-" ? 0 : Number(parts[1]) || 0;
      const filePath = parts.slice(2).join("\t");
      totalAdded += added;
      totalRemoved += removed;
      statsMap.set(filePath, { added, removed });
    }
  }

  const allPaths = new Set([...statusMap.keys(), ...statsMap.keys()]);
  const files = [...allPaths].sort().map((filePath) => ({
    status: statusMap.get(filePath) || "M",
    path: filePath,
    added: statsMap.get(filePath)?.added || 0,
    removed: statsMap.get(filePath)?.removed || 0,
  }));

  let rawDiff = diffRes.exitCode === 0 ? diffRes.stdout : "";
  if (rawDiff.length > MAX_DIFF_BYTES) {
    rawDiff = rawDiff.slice(0, MAX_DIFF_BYTES) + "\n\n... [diff truncated at 256 KB] ...\n";
  }

  return {
    isGitRepo: true,
    branch,
    files,
    rawDiff,
    totalAdded,
    totalRemoved,
  };
}

function capOutput(str) {
  if (str.length <= MAX_EXEC_OUTPUT_BYTES) return str;
  return str.slice(0, MAX_EXEC_OUTPUT_BYTES) + "\n... [output truncated] ...\n";
}

export async function execProjectCommand({
  rootRealPath,
  projectId,
  command,
  timeoutMs = 30000,
  commandHistory = null,
}) {
  if (process.env.AG_DISABLE_EXEC === "1") {
    throw httpError(403, "Remote shell execution is disabled via AG_DISABLE_EXEC=1");
  }
  const cmd = String(command || "").trim();
  if (!cmd) {
    throw httpError(400, "Command is required");
  }

  const clampedTimeout = Math.min(Math.max(Number(timeoutMs) || 30000, 1000), 120000);
  const startMs = Date.now();

  const isWin = process.platform === "win32";
  const exe = isWin ? "powershell.exe" : "/bin/sh";
  const args = isWin
    ? ["-NoProfile", "-NonInteractive", "-Command", cmd]
    : ["-lc", cmd];

  const res = await runCommandAsync(exe, args, {
    cwd: rootRealPath,
    timeout: clampedTimeout,
    maxBuffer: 512 * 1024,
    windowsHide: true,
  });

  const durationMs = Date.now() - startMs;
  const result = {
    id: crypto.randomUUID(),
    projectId,
    cwd: rootRealPath,
    command: cmd,
    exitCode: res.exitCode,
    stdout: capOutput(res.stdout),
    stderr: capOutput(res.stderr),
    durationMs,
    createdAt: new Date().toISOString(),
  };

  if (commandHistory) {
    commandHistory.record(result);
  }
  return result;
}
