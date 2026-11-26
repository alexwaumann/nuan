import type { MediaStore } from "../media/store.js";
import type { Store } from "../store.js";
import type { Connector, ConnectorConversation, ConnectorMessage, SendResult } from "./types.js";

const NO_CONTACT = "unassigned";

/**
 * Local threads keyed by contact. The owner pastes/uploads messages in and
 * copies/shares renders out; "sending" always returns a manual handoff.
 */
export class ManualConnector implements Connector {
  readonly id = "manual";
  readonly displayName = "Manual (copy & share)";
  readonly capabilities = {
    listConversations: true,
    readHistory: true,
    fetchMedia: true,
    sendText: false,
    sendAudio: false,
    handoff: true,
  };

  constructor(
    private readonly store: Store,
    private readonly media: MediaStore,
  ) {}

  authState() {
    return { status: "not_required" } as const;
  }

  async listConversations(): Promise<ConnectorConversation[]> {
    const contacts = this.store.listContacts();
    const convs: ConnectorConversation[] = contacts.map((c) => ({
      id: c.id,
      title: c.name,
      contactId: c.id,
      lastMessageAt: this.store.listMessages({ contactId: c.id, limit: 1 })[0]?.createdAt ?? null,
    }));
    convs.push({ id: NO_CONTACT, title: "No contact", contactId: null, lastMessageAt: null });
    return convs;
  }

  async listMessages(conversationId: string, opts: { limit?: number; before?: string } = {}): Promise<ConnectorMessage[]> {
    const items =
      conversationId === NO_CONTACT
        ? this.store.listMessages({ ...opts, limit: opts.limit ?? 50 }).filter((m) => m.contactId === null)
        : this.store.listMessages({ ...opts, contactId: conversationId });
    return items.map((m) => ({
      id: m.id,
      conversationId,
      fromOwner: m.direction === "reply",
      text: m.inputText ?? m.intent?.transcript ?? null,
      mediaId: m.audioMediaId,
      at: m.createdAt,
    }));
  }

  async fetchMedia(mediaId: string) {
    const f = this.media.resolve(mediaId);
    return f ? { path: f.path, mime: f.mime } : null;
  }

  async sendText(_conversationId: string, text: string): Promise<SendResult> {
    return { kind: "handoff", instructions: "Copy the text and send it yourself in your chat app.", text };
  }

  async sendAudio(_conversationId: string, mediaId: string): Promise<SendResult> {
    return { kind: "handoff", instructions: "Share or download the audio (or the video card) and send it yourself.", mediaId };
  }
}
