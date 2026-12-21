import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";

const SAFE_ID_RE = /^[a-f0-9-]+$/i;

const MIME_BY_EXT = {
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".webp": "image/webp",
  ".heic": "image/heic",
  ".svg": "image/svg+xml",
  ".pdf": "application/pdf",
  ".txt": "text/plain; charset=utf-8",
  ".md": "text/markdown; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".csv": "text/csv; charset=utf-8",
  ".log": "text/plain; charset=utf-8",
  ".zip": "application/zip",
  ".mp3": "audio/mpeg",
  ".m4a": "audio/mp4",
  ".wav": "audio/wav",
  ".mp4": "video/mp4",
  ".mov": "video/quicktime",
  ".swift": "text/plain; charset=utf-8",
  ".js": "text/plain; charset=utf-8",
  ".mjs": "text/plain; charset=utf-8",
  ".ts": "text/plain; charset=utf-8",
  ".py": "text/plain; charset=utf-8",
  ".html": "text/html; charset=utf-8",
  ".xml": "application/xml; charset=utf-8",
};

export function guessMimeType(filename, fallback = "application/octet-stream") {
  const ext = path.extname(String(filename || "")).toLowerCase();
  return MIME_BY_EXT[ext] || fallback;
}

export function sanitizeFilename(rawName) {
  const base = path.basename(String(rawName || "attachment.bin"));
  const cleaned = base
    .replace(/[<>:"/\\|?*\x00-\x1f]/g, "_")
    .replace(/\s+/g, " ")
    .trim();
  if (!cleaned || cleaned === "." || cleaned === "..") {
    return "attachment.bin";
  }
  return cleaned.slice(0, 180);
}

export class AttachmentStore {
  constructor(attachmentsDir) {
    this.attachmentsDir = attachmentsDir;
    fs.mkdirSync(this.attachmentsDir, { recursive: true });
  }

  saveAttachment({ filename, mimeType, buffer, conversationId = null }) {
    if (!Buffer.isBuffer(buffer) && !(buffer instanceof Uint8Array)) {
      throw new Error("Attachment data must be a Buffer");
    }
    const id = crypto.randomUUID();
    const safeFilename = sanitizeFilename(filename);
    const resolvedMime =
      mimeType && String(mimeType).trim()
        ? String(mimeType).trim()
        : guessMimeType(safeFilename);

    const itemDir = path.join(this.attachmentsDir, id);
    fs.mkdirSync(itemDir, { recursive: true });

    const savedPath = path.join(itemDir, safeFilename);
    fs.writeFileSync(savedPath, buffer);

    const meta = {
      id,
      filename: safeFilename,
      mimeType: resolvedMime,
      sizeBytes: buffer.length,
      savedPath,
      createdAt: new Date().toISOString(),
      conversationId: conversationId || null,
    };

    fs.writeFileSync(
      path.join(this.attachmentsDir, `${id}.json`),
      JSON.stringify(meta, null, 2) + "\n",
      "utf8"
    );

    return {
      id: meta.id,
      filename: meta.filename,
      mimeType: meta.mimeType,
      sizeBytes: meta.sizeBytes,
      createdAt: meta.createdAt,
      conversationId: meta.conversationId,
    };
  }

  getAttachmentMeta(id) {
    if (!id || !SAFE_ID_RE.test(String(id))) {
      return null;
    }
    const metaPath = path.join(this.attachmentsDir, `${id}.json`);
    if (!fs.existsSync(metaPath)) {
      return null;
    }
    try {
      const meta = JSON.parse(fs.readFileSync(metaPath, "utf8"));
      if (!meta || !meta.savedPath || !fs.existsSync(meta.savedPath)) {
        return null;
      }
      return meta;
    } catch {
      return null;
    }
  }

  getAttachmentStream(id) {
    const meta = this.getAttachmentMeta(id);
    if (!meta) return null;
    return {
      meta,
      stream: fs.createReadStream(meta.savedPath),
    };
  }

  resolveAttachmentMetas(attachmentIds) {
    if (!Array.isArray(attachmentIds) || attachmentIds.length === 0) {
      return [];
    }
    const metas = [];
    for (const id of attachmentIds) {
      const meta = this.getAttachmentMeta(id);
      if (meta) metas.push(meta);
    }
    return metas;
  }

  buildPromptWithAttachments(promptText, attachmentMetas) {
    const cleanPrompt = String(promptText || "").trim();
    if (!Array.isArray(attachmentMetas) || attachmentMetas.length === 0) {
      return cleanPrompt;
    }
    const lines = attachmentMetas.map((m) => {
      const forwardPath = String(m.savedPath).replace(/\\/g, "/");
      return `[Attached File: ${m.filename} | id=${m.id} | mime=${m.mimeType} | size=${m.sizeBytes} | path=${forwardPath}]`;
    });
    const suffix =
      lines.join("\n") +
      "\n(Use read_file on the attached file path(s) above to view or inspect them.)";
    return cleanPrompt ? `${cleanPrompt}\n\n${suffix}` : suffix;
  }
}
