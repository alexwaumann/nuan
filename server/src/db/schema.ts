import { index, integer, sqliteTable, text } from "drizzle-orm/sqlite-core";

export const settingsTable = sqliteTable("settings", {
  id: integer("id").primaryKey(),
  json: text("json").notNull(),
});

export const contactsTable = sqliteTable("contacts", {
  id: text("id").primaryKey(),
  json: text("json").notNull(),
  createdAt: text("created_at").notNull(),
});

export const messagesTable = sqliteTable(
  "messages",
  {
    id: text("id").primaryKey(),
    connectorId: text("connector_id").notNull(),
    contactId: text("contact_id"),
    direction: text("direction").notNull(),
    sourceLang: text("source_lang").notNull(),
    targetLang: text("target_lang").notNull(),
    inputKind: text("input_kind").notNull(),
    inputText: text("input_text"),
    audioMediaId: text("audio_media_id"),
    /** Path of a not-yet-extracted upload (deleted after extraction). */
    pendingUpload: text("pending_upload"),
    status: text("status").notNull(),
    error: text("error"),
    intentJson: text("intent_json"),
    intentEdited: integer("intent_edited", { mode: "boolean" }).notNull().default(false),
    /** Internal: render request to run automatically after the intent (reply + tone). */
    autoRenderJson: text("auto_render_json"),
    createdAt: text("created_at").notNull(),
    updatedAt: text("updated_at").notNull(),
  },
  (t) => [index("messages_contact_created").on(t.contactId, t.createdAt), index("messages_created").on(t.createdAt)],
);

export const rendersTable = sqliteTable(
  "renders",
  {
    id: text("id").primaryKey(),
    messageId: text("message_id").notNull(),
    json: text("json").notNull(),
    createdAt: text("created_at").notNull(),
  },
  (t) => [index("renders_message").on(t.messageId)],
);

export const mediaTable = sqliteTable("media", {
  id: text("id").primaryKey(),
  /** Path relative to DATA_DIR/media. */
  file: text("file").notNull(),
  mime: text("mime").notNull(),
  kind: text("kind").notNull(),
  size: integer("size").notNull(),
  messageId: text("message_id"),
  createdAt: text("created_at").notNull(),
  /** Set when the file was removed (retention sweep or deletion); the row stays. */
  purgedAt: text("purged_at"),
});

/** DDL kept next to the table definitions; run on every start (idempotent). */
export const DDL = `
CREATE TABLE IF NOT EXISTS settings (id INTEGER PRIMARY KEY, json TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS contacts (id TEXT PRIMARY KEY, json TEXT NOT NULL, created_at TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS messages (
  id TEXT PRIMARY KEY,
  connector_id TEXT NOT NULL,
  contact_id TEXT,
  direction TEXT NOT NULL,
  source_lang TEXT NOT NULL,
  target_lang TEXT NOT NULL,
  input_kind TEXT NOT NULL,
  input_text TEXT,
  audio_media_id TEXT,
  pending_upload TEXT,
  status TEXT NOT NULL,
  error TEXT,
  intent_json TEXT,
  intent_edited INTEGER NOT NULL DEFAULT 0,
  auto_render_json TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS messages_contact_created ON messages (contact_id, created_at);
CREATE INDEX IF NOT EXISTS messages_created ON messages (created_at);
CREATE TABLE IF NOT EXISTS renders (id TEXT PRIMARY KEY, message_id TEXT NOT NULL, json TEXT NOT NULL, created_at TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS renders_message ON renders (message_id);
CREATE TABLE IF NOT EXISTS media (
  id TEXT PRIMARY KEY,
  file TEXT NOT NULL,
  mime TEXT NOT NULL,
  kind TEXT NOT NULL,
  size INTEGER NOT NULL,
  message_id TEXT,
  created_at TEXT NOT NULL,
  purged_at TEXT
);
`;
