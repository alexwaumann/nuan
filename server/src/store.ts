import { randomUUID } from "node:crypto";
import { and, asc, desc, eq, isNotNull, isNull, lt, or } from "drizzle-orm";
import {
  Contact,
  ContactInput,
  Intent,
  Render,
  Settings,
  type Direction,
  type Message,
  type MessageStatus,
  type Register,
  type ToneChoice,
} from "@translate/shared";
import type { Db } from "./db/index.js";
import { contactsTable, mediaTable, messagesTable, rendersTable, settingsTable } from "./db/schema.js";
import { DEFAULT_VOICE } from "./voices.js";

export const DEFAULT_SETTINGS: Settings = {
  ownerLang: "en",
  otherLang: "th",
  ownerGender: "male",
  defaultRegister: "casual",
  defaultWantAudio: true,
  voice: DEFAULT_VOICE,
  confirmIntentFirst: false,
  retentionDays: 7,
};

/**
 * Values for contact fields added after the first release. Stored contacts are JSON
 * blobs, so older rows are filled in at read time (and unknown keys such as a
 * removed `defaultTone` are dropped by the schema); the next save rewrites them.
 */
export const CONTACT_FIELD_DEFAULTS: Pick<Contact, "origin" | "defaultWantAudio"> = {
  origin: "",
  defaultWantAudio: true,
};

/**
 * Render to run automatically once a reply's intent is ready. Unset fields are
 * resolved when the render runs (see `defaults.ts`).
 */
export interface AutoRender {
  tone?: ToneChoice;
  register?: Register;
  wantAudio?: boolean;
}

export type MessageRow = typeof messagesTable.$inferSelect;
export type MediaRow = typeof mediaTable.$inferSelect;

export const newId = () => randomUUID().replace(/-/g, "").slice(0, 20);
export const nowIso = () => new Date().toISOString();

/** Stored contact JSON -> Contact, tolerating rows written before newer fields existed. */
export function parseContact(json: string, id: string): Contact {
  return Contact.parse({ ...CONTACT_FIELD_DEFAULTS, ...JSON.parse(json), id });
}

export class Store {
  constructor(readonly db: Db) {}

  // ---------- settings ----------

  getSettings(): Settings {
    const row = this.db.select().from(settingsTable).where(eq(settingsTable.id, 1)).get();
    if (!row) return { ...DEFAULT_SETTINGS };
    const parsed = Settings.safeParse({ ...DEFAULT_SETTINGS, ...JSON.parse(row.json) });
    return parsed.success ? parsed.data : { ...DEFAULT_SETTINGS };
  }

  saveSettings(s: Settings): Settings {
    const json = JSON.stringify(s);
    this.db.insert(settingsTable).values({ id: 1, json }).onConflictDoUpdate({ target: settingsTable.id, set: { json } }).run();
    return s;
  }

  // ---------- contacts ----------

  listContacts(): Contact[] {
    return this.db
      .select()
      .from(contactsTable)
      .orderBy(asc(contactsTable.createdAt))
      .all()
      .map((r) => parseContact(r.json, r.id));
  }

  getContact(id: string): Contact | null {
    const r = this.db.select().from(contactsTable).where(eq(contactsTable.id, id)).get();
    return r ? parseContact(r.json, r.id) : null;
  }

  createContact(input: ContactInput): Contact {
    const id = newId();
    this.db.insert(contactsTable).values({ id, json: JSON.stringify(input), createdAt: nowIso() }).run();
    return { ...input, id };
  }

  updateContact(id: string, input: ContactInput): Contact {
    this.db.update(contactsTable).set({ json: JSON.stringify(input) }).where(eq(contactsTable.id, id)).run();
    return { ...input, id };
  }

  deleteContact(id: string) {
    this.db.delete(contactsTable).where(eq(contactsTable.id, id)).run();
    this.db.update(messagesTable).set({ contactId: null }).where(eq(messagesTable.contactId, id)).run();
  }

  // ---------- messages ----------

  insertMessage(row: {
    id?: string;
    connectorId: string;
    contactId: string | null;
    direction: Direction;
    sourceLang: string;
    targetLang: string;
    inputKind: Message["inputKind"];
    inputText: string | null;
    pendingUpload: string | null;
    autoRender: AutoRender | null;
  }): string {
    const id = row.id ?? newId();
    const now = nowIso();
    this.db
      .insert(messagesTable)
      .values({
        id,
        connectorId: row.connectorId,
        contactId: row.contactId,
        direction: row.direction,
        sourceLang: row.sourceLang,
        targetLang: row.targetLang,
        inputKind: row.inputKind,
        inputText: row.inputText,
        audioMediaId: null,
        pendingUpload: row.pendingUpload,
        status: "queued",
        error: null,
        intentJson: null,
        intentEdited: false,
        autoRenderJson: row.autoRender ? JSON.stringify(row.autoRender) : null,
        createdAt: now,
        updatedAt: now,
      })
      .run();
    return id;
  }

  getMessageRow(id: string): MessageRow | undefined {
    return this.db.select().from(messagesTable).where(eq(messagesTable.id, id)).get();
  }

  updateMessage(
    id: string,
    patch: Partial<{
      status: MessageStatus;
      error: string | null;
      intent: Intent | null;
      intentEdited: boolean;
      audioMediaId: string | null;
      pendingUpload: string | null;
      autoRender: AutoRender | null;
    }>,
  ) {
    const set: Partial<MessageRow> = { updatedAt: nowIso() };
    if (patch.status !== undefined) set.status = patch.status;
    if (patch.error !== undefined) set.error = patch.error;
    if (patch.intent !== undefined) set.intentJson = patch.intent ? JSON.stringify(patch.intent) : null;
    if (patch.intentEdited !== undefined) set.intentEdited = patch.intentEdited;
    if (patch.audioMediaId !== undefined) set.audioMediaId = patch.audioMediaId;
    if (patch.pendingUpload !== undefined) set.pendingUpload = patch.pendingUpload;
    if (patch.autoRender !== undefined) set.autoRenderJson = patch.autoRender ? JSON.stringify(patch.autoRender) : null;
    this.db.update(messagesTable).set(set).where(eq(messagesTable.id, id)).run();
  }

  getMessage(id: string): Message | null {
    const row = this.getMessageRow(id);
    return row ? this.toMessage(row) : null;
  }

  listMessages(opts: { contactId?: string; limit?: number; before?: string }): Message[] {
    const limit = Math.min(Math.max(opts.limit ?? 50, 1), 200);
    const conds = [];
    if (opts.contactId) conds.push(eq(messagesTable.contactId, opts.contactId));
    if (opts.before) {
      const ref = this.getMessageRow(opts.before);
      if (ref) {
        conds.push(
          or(lt(messagesTable.createdAt, ref.createdAt), and(eq(messagesTable.createdAt, ref.createdAt), lt(messagesTable.id, ref.id))),
        );
      } else if (!Number.isNaN(Date.parse(opts.before))) {
        conds.push(lt(messagesTable.createdAt, new Date(opts.before).toISOString()));
      }
    }
    return this.db
      .select()
      .from(messagesTable)
      .where(conds.length ? and(...conds) : undefined)
      .orderBy(desc(messagesTable.createdAt), desc(messagesTable.id))
      .limit(limit)
      .all()
      .map((r) => this.toMessage(r));
  }

  /** Most recent messages with a contact that have an intent, oldest first (for prompt context). */
  recentWithContact(contactId: string, excludeId: string, n: number): Message[] {
    return this.db
      .select()
      .from(messagesTable)
      .where(eq(messagesTable.contactId, contactId))
      .orderBy(desc(messagesTable.createdAt))
      .limit(n + 1)
      .all()
      .filter((r) => r.id !== excludeId && r.intentJson)
      .slice(0, n)
      .reverse()
      .map((r) => this.toMessage(r));
  }

  /** Messages that were mid-pipeline (used at startup to fail interrupted jobs). */
  inFlightMessages(): MessageRow[] {
    return this.db
      .select()
      .from(messagesTable)
      .where(or(eq(messagesTable.status, "queued"), eq(messagesTable.status, "extracting_audio"), eq(messagesTable.status, "understanding")))
      .all();
  }

  pendingAutoRenders(): MessageRow[] {
    return this.db.select().from(messagesTable).where(isNotNull(messagesTable.autoRenderJson)).all();
  }

  deleteMessage(id: string) {
    this.db.delete(rendersTable).where(eq(rendersTable.messageId, id)).run();
    this.db.delete(messagesTable).where(eq(messagesTable.id, id)).run();
  }

  autoRenderOf(row: MessageRow): AutoRender | null {
    return row.autoRenderJson ? (JSON.parse(row.autoRenderJson) as AutoRender) : null;
  }

  toMessage(row: MessageRow): Message {
    let intent: Intent | null = null;
    if (row.intentJson) {
      const parsed = Intent.safeParse(JSON.parse(row.intentJson));
      intent = parsed.success ? parsed.data : null;
    }
    return {
      id: row.id,
      connectorId: row.connectorId,
      contactId: row.contactId,
      direction: row.direction as Direction,
      sourceLang: row.sourceLang,
      targetLang: row.targetLang,
      inputKind: row.inputKind as Message["inputKind"],
      inputText: row.inputText,
      audioMediaId: row.audioMediaId,
      status: row.status as MessageStatus,
      error: row.error,
      intent,
      intentEdited: row.intentEdited,
      renders: this.rendersFor(row.id),
      createdAt: row.createdAt,
    };
  }

  // ---------- renders ----------

  rendersFor(messageId: string): Render[] {
    return this.db
      .select()
      .from(rendersTable)
      .where(eq(rendersTable.messageId, messageId))
      .orderBy(asc(rendersTable.createdAt))
      .all()
      .map((r) => Render.parse(JSON.parse(r.json)));
  }

  insertRender(render: Render) {
    this.db
      .insert(rendersTable)
      .values({ id: render.id, messageId: render.messageId, json: JSON.stringify(render), createdAt: render.createdAt })
      .run();
  }

  // ---------- media ----------

  insertMedia(row: Omit<MediaRow, "purgedAt">) {
    this.db.insert(mediaTable).values({ ...row, purgedAt: null }).run();
  }

  getMedia(id: string): MediaRow | undefined {
    return this.db.select().from(mediaTable).where(eq(mediaTable.id, id)).get();
  }

  liveMedia(): MediaRow[] {
    return this.db.select().from(mediaTable).where(isNull(mediaTable.purgedAt)).all();
  }

  mediaForMessage(messageId: string): MediaRow[] {
    return this.db.select().from(mediaTable).where(eq(mediaTable.messageId, messageId)).all();
  }

  markMediaPurged(id: string) {
    this.db.update(mediaTable).set({ purgedAt: nowIso() }).where(eq(mediaTable.id, id)).run();
  }

  deleteMediaRows(messageId: string) {
    this.db.delete(mediaTable).where(eq(mediaTable.messageId, messageId)).run();
  }
}
