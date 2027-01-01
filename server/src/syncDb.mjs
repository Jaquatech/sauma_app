import fs from "node:fs";
import path from "node:path";
import { EventEmitter } from "node:events";

const SCHEMA_SQL = `
CREATE TABLE IF NOT EXISTS sessions (
  id TEXT PRIMARY KEY,
  agent_id TEXT NOT NULL,
  project_id TEXT,
  cwd TEXT,
  title TEXT,
  model TEXT,
  pinned INTEGER NOT NULL DEFAULT 0,
  starred INTEGER NOT NULL DEFAULT 0,
  archived INTEGER NOT NULL DEFAULT 0,
  run_state TEXT NOT NULL DEFAULT 'RUN_STATE_IDLE',
  summary TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS messages (
  id TEXT PRIMARY KEY,
  session_id TEXT NOT NULL,
  step_index INTEGER NOT NULL,
  role TEXT NOT NULL,
  text TEXT NOT NULL DEFAULT '',
  thinking TEXT,
  tool_calls_json TEXT NOT NULL DEFAULT '[]',
  attachments_json TEXT NOT NULL DEFAULT '[]',
  model TEXT,
  is_complete INTEGER NOT NULL DEFAULT 1,
  created_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_messages_session ON messages(session_id, step_index);

CREATE TABLE IF NOT EXISTS sync_events (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  session_id TEXT NOT NULL,
  event_type TEXT NOT NULL,
  payload_json TEXT NOT NULL,
  created_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_sync_events_session_seq ON sync_events(session_id, seq);
`;

function rowToConversation(row) {
  return {
    id: row.id,
    metadata: {
      createTime: row.created_at,
      projectId: row.project_id || undefined,
      agentId: row.agent_id,
    },
    annotations: {
      title: row.title || undefined,
      pinned: Boolean(row.pinned),
      starred: Boolean(row.starred),
      archived: Boolean(row.archived),
    },
    state: {
      summary: row.summary || "",
      runState: row.run_state || "RUN_STATE_IDLE",
      updateTime: row.updated_at,
    },
  };
}

function rowToMessage(row) {
  let toolCalls = [];
  let attachments = [];
  try {
    toolCalls = JSON.parse(row.tool_calls_json || "[]");
  } catch {
    toolCalls = [];
  }
  try {
    attachments = JSON.parse(row.attachments_json || "[]");
  } catch {
    attachments = [];
  }
  return {
    id: row.id,
    stepIndex: row.step_index,
    role: row.role,
    text: row.text || "",
    attachments,
    thinking: row.thinking || undefined,
    toolCalls,
    model: row.model || undefined,
    createdAt: row.created_at,
    isComplete: Boolean(row.is_complete),
  };
}

export class SaumaSyncDB {
  constructor(dbPath = ":memory:") {
    this.dbPath = dbPath;
    this.events = new EventEmitter();
    this.events.setMaxListeners(100);
    this.db = null;
    this.engine = "memory";
    this._memSeq = 0;
    this._memSessions = new Map();
    this._memMessages = new Map();
    this._memEvents = [];
    this._lastHashes = new Map();
    this._readyPromise = null;
  }

  async init() {
    if (this._readyPromise) return this._readyPromise;
    this._readyPromise = (async () => {
      try {
        const mod = await import("node:sqlite");
        if (mod && typeof mod.DatabaseSync === "function") {
          if (this.dbPath !== ":memory:") {
            fs.mkdirSync(path.dirname(this.dbPath), { recursive: true });
          }
          this.db = new mod.DatabaseSync(this.dbPath);
          if (this.dbPath !== ":memory:") {
            this.db.exec("PRAGMA journal_mode = WAL;");
            this.db.exec("PRAGMA synchronous = NORMAL;");
          }
          this.db.exec(SCHEMA_SQL);
          this.engine = "node:sqlite";
        }
      } catch {
        this.db = null;
        this.engine = "memory";
      }
      return this;
    })();
    return this._readyPromise;
  }

  close() {
    if (this.db) {
      try {
        this.db.close();
      } catch {
        // Ignore double-close
      }
      this.db = null;
    }
  }

  _appendEvent(sessionId, eventType, payload) {
    const now = new Date().toISOString();
    const payloadJson = JSON.stringify(payload);
    let seq = 0;
    if (this.db) {
      const info = this.db
        .prepare(
          "INSERT INTO sync_events (session_id, event_type, payload_json, created_at) VALUES (?, ?, ?, ?)"
        )
        .run(sessionId, eventType, payloadJson, now);
      seq = Number(info.lastInsertRowid);
    } else {
      seq = ++this._memSeq;
      this._memEvents.push({
        seq,
        session_id: sessionId,
        event_type: eventType,
        payload_json: payloadJson,
        created_at: now,
      });
      if (this._memEvents.length > 5000) {
        this._memEvents.splice(0, this._memEvents.length - 5000);
      }
    }
    this.events.emit(`session:${sessionId}`, { seq, sessionId, eventType, payload, createdAt: now });
    return seq;
  }

  createSession({
    id,
    agentId = "antigravity-desktop",
    projectId = null,
    cwd = null,
    title = "",
    model = null,
    summary = "",
    runState = "RUN_STATE_IDLE",
  }) {
    const now = new Date().toISOString();
    const row = {
      id,
      agent_id: agentId,
      project_id: projectId,
      cwd,
      title,
      model,
      pinned: 0,
      starred: 0,
      archived: 0,
      run_state: runState,
      summary,
      created_at: now,
      updated_at: now,
    };
    if (this.db) {
      this.db
        .prepare(
          `INSERT INTO sessions (id, agent_id, project_id, cwd, title, model, pinned, starred, archived, run_state, summary, created_at, updated_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
        )
        .run(
          row.id,
          row.agent_id,
          row.project_id,
          row.cwd,
          row.title,
          row.model,
          row.pinned,
          row.starred,
          row.archived,
          row.run_state,
          row.summary,
          row.created_at,
          row.updated_at
        );
    } else {
      this._memSessions.set(id, row);
    }
    const conversation = rowToConversation(row);
    this._appendEvent(id, "session_created", { conversation });
    return conversation;
  }

  getSessionRow(id) {
    if (this.db) {
      return this.db.prepare("SELECT * FROM sessions WHERE id = ?").get(id) || null;
    }
    return this._memSessions.get(id) || null;
  }

  getSession(id) {
    const row = this.getSessionRow(id);
    return row ? rowToConversation(row) : null;
  }

  listSessions({ projectId, includeArchived = false } = {}) {
    let rows;
    if (this.db) {
      rows = this.db.prepare("SELECT * FROM sessions ORDER BY updated_at DESC").all();
    } else {
      rows = Array.from(this._memSessions.values()).sort((a, b) =>
        b.updated_at.localeCompare(a.updated_at)
      );
    }
    return rows
      .filter((r) => {
        if (!includeArchived && r.archived) return false;
        if (projectId && r.project_id !== projectId) return false;
        return r.id.startsWith("acp_");
      })
      .map(rowToConversation);
  }

  updateSessionAnnotations(id, patch = {}) {
    const row = this.getSessionRow(id);
    if (!row) return null;
    const updated = {
      ...row,
      title: patch.title !== undefined ? String(patch.title) : row.title,
      pinned: patch.pinned !== undefined ? (patch.pinned ? 1 : 0) : row.pinned,
      starred: patch.starred !== undefined ? (patch.starred ? 1 : 0) : row.starred,
      archived: patch.archived !== undefined ? (patch.archived ? 1 : 0) : row.archived,
      updated_at: new Date().toISOString(),
    };
    if (this.db) {
      this.db
        .prepare(
          "UPDATE sessions SET title = ?, pinned = ?, starred = ?, archived = ?, updated_at = ? WHERE id = ?"
        )
        .run(
          updated.title,
          updated.pinned,
          updated.starred,
          updated.archived,
          updated.updated_at,
          id
        );
    } else {
      this._memSessions.set(id, updated);
    }
    const conversation = rowToConversation(updated);
    this._appendEvent(id, "session_updated", { conversation });
    return conversation;
  }

  setSessionRunState(id, runState, summary = undefined) {
    const row = this.getSessionRow(id);
    if (!row) return null;
    const nextSummary = summary !== undefined ? String(summary) : row.summary;
    const updatedAt = new Date().toISOString();
    if (this.db) {
      this.db
        .prepare("UPDATE sessions SET run_state = ?, summary = ?, updated_at = ? WHERE id = ?")
        .run(runState, nextSummary, updatedAt, id);
    } else {
      row.run_state = runState;
      row.summary = nextSummary;
      row.updated_at = updatedAt;
      this._memSessions.set(id, row);
    }
    const seq = this._appendEvent(id, "run_state", { runState, summary: nextSummary });
    return { seq, runState, summary: nextSummary };
  }

  deleteSession(id) {
    if (this.db) {
      this.db.prepare("DELETE FROM messages WHERE session_id = ?").run(id);
      this.db.prepare("DELETE FROM sync_events WHERE session_id = ?").run(id);
      this.db.prepare("DELETE FROM sessions WHERE id = ?").run(id);
    } else {
      this._memSessions.delete(id);
      for (const [mid, m] of this._memMessages.entries()) {
        if (m.session_id === id) this._memMessages.delete(mid);
      }
      this._memEvents = this._memEvents.filter((e) => e.session_id !== id);
    }
    this._lastHashes.delete(id);
  }

  getMessages(sessionId) {
    if (this.db) {
      const rows = this.db
        .prepare("SELECT * FROM messages WHERE session_id = ? ORDER BY step_index ASC, id ASC")
        .all(sessionId);
      return rows.map(rowToMessage);
    }
    return Array.from(this._memMessages.values())
      .filter((m) => m.session_id === sessionId)
      .sort((a, b) => a.step_index - b.step_index || a.id.localeCompare(b.id))
      .map(rowToMessage);
  }

  upsertMessage(sessionId, msg) {
    const now = msg.createdAt || new Date().toISOString();
    const row = {
      id: String(msg.id),
      session_id: sessionId,
      step_index: Number(msg.stepIndex ?? 0),
      role: String(msg.role || "assistant"),
      text: String(msg.text || ""),
      thinking: msg.thinking ? String(msg.thinking) : null,
      tool_calls_json: JSON.stringify(Array.isArray(msg.toolCalls) ? msg.toolCalls : []),
      attachments_json: JSON.stringify(Array.isArray(msg.attachments) ? msg.attachments : []),
      model: msg.model ? String(msg.model) : null,
      is_complete: msg.isComplete === false ? 0 : 1,
      created_at: now,
    };

    if (this.db) {
      this.db
        .prepare(
          `INSERT INTO messages (id, session_id, step_index, role, text, thinking, tool_calls_json, attachments_json, model, is_complete, created_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
           ON CONFLICT(id) DO UPDATE SET
             text = excluded.text,
             thinking = excluded.thinking,
             tool_calls_json = excluded.tool_calls_json,
             attachments_json = excluded.attachments_json,
             model = excluded.model,
             is_complete = excluded.is_complete`
        )
        .run(
          row.id,
          row.session_id,
          row.step_index,
          row.role,
          row.text,
          row.thinking,
          row.tool_calls_json,
          row.attachments_json,
          row.model,
          row.is_complete,
          row.created_at
        );
      this.db
        .prepare("UPDATE sessions SET updated_at = ? WHERE id = ?")
        .run(new Date().toISOString(), sessionId);
    } else {
      this._memMessages.set(row.id, row);
      const s = this._memSessions.get(sessionId);
      if (s) s.updated_at = new Date().toISOString();
    }

    const message = rowToMessage(row);
    const seq = this._appendEvent(sessionId, "message_upsert", { message });
    return { seq, message };
  }

  syncTranscriptSnapshot(sessionId, conversationMeta, messages) {
    const prevMap = this._lastHashes.get(sessionId) || new Map();
    const nextMap = new Map();

    const runState = conversationMeta?.state?.runState || "RUN_STATE_IDLE";
    const prevState = prevMap.get("__run_state__");
    if (prevState !== runState) {
      this._appendEvent(sessionId, "run_state", {
        runState,
        summary: conversationMeta?.state?.summary || "",
      });
    }
    nextMap.set("__run_state__", runState);

    for (const msg of messages || []) {
      const signature = JSON.stringify([
        msg.text || "",
        msg.thinking || "",
        msg.toolCalls || [],
        msg.isComplete ?? true,
      ]);
      nextMap.set(msg.id, signature);
      if (prevMap.get(msg.id) !== signature) {
        this._appendEvent(sessionId, "message_upsert", { message: msg });
      }
    }
    this._lastHashes.set(sessionId, nextMap);
    return this.getLatestSeq(sessionId);
  }

  getLatestSeq(sessionId) {
    if (this.db) {
      const row = this.db
        .prepare("SELECT MAX(seq) AS maxSeq FROM sync_events WHERE session_id = ?")
        .get(sessionId);
      return Number(row?.maxSeq || 0);
    }
    let maxSeq = 0;
    for (const ev of this._memEvents) {
      if (ev.session_id === sessionId && ev.seq > maxSeq) maxSeq = ev.seq;
    }
    return maxSeq;
  }

  getLastActivityAt(sessionId) {
    if (this.db) {
      const evRow = this.db
        .prepare(
          "SELECT created_at FROM sync_events WHERE session_id = ? ORDER BY seq DESC LIMIT 1"
        )
        .get(sessionId);
      if (evRow?.created_at) return evRow.created_at;
      const sessRow = this.db
        .prepare("SELECT updated_at FROM sessions WHERE id = ?")
        .get(sessionId);
      return sessRow?.updated_at || null;
    }
    let latest = null;
    for (const ev of this._memEvents) {
      if (ev.session_id === sessionId) latest = ev.created_at;
    }
    if (latest) return latest;
    return this._memSessions.get(sessionId)?.updated_at || null;
  }

  getEventsAfter(sessionId, afterSeq = 0, limit = 500) {
    const safeAfter = Math.max(0, Number(afterSeq) || 0);
    const safeLimit = Math.min(Math.max(1, Number(limit) || 500), 1000);
    let rows;
    if (this.db) {
      rows = this.db
        .prepare(
          "SELECT seq, session_id, event_type, payload_json, created_at FROM sync_events WHERE session_id = ? AND seq > ? ORDER BY seq ASC LIMIT ?"
        )
        .all(sessionId, safeAfter, safeLimit);
    } else {
      rows = this._memEvents
        .filter((e) => e.session_id === sessionId && e.seq > safeAfter)
        .slice(0, safeLimit);
    }
    const events = rows.map((r) => {
      let payload = {};
      try {
        payload = JSON.parse(r.payload_json || "{}");
      } catch {
        payload = {};
      }
      return {
        seq: Number(r.seq),
        sessionId: r.session_id,
        type: r.event_type,
        payload,
        createdAt: r.created_at,
      };
    });
    const latestSeq = events.length > 0 ? events[events.length - 1].seq : this.getLatestSeq(sessionId);
    return { sessionId, latestSeq, events };
  }
}
