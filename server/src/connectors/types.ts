/**
 * Connector seam: where messages come from and how replies get out. Only the
 * `manual` connector exists — the app never sends anything on the owner's behalf.
 */

export interface ConnectorCapabilities {
  listConversations: boolean;
  readHistory: boolean;
  fetchMedia: boolean;
  sendText: boolean;
  sendAudio: boolean;
  [key: string]: unknown;
}

export type ConnectorAuthState =
  | { status: "not_required" }
  | { status: "connected"; account?: string }
  | { status: "disconnected"; reason?: string };

export interface ConnectorConversation {
  id: string;
  title: string;
  contactId: string | null;
  lastMessageAt: string | null;
}

export interface ConnectorMessage {
  id: string;
  conversationId: string;
  fromOwner: boolean;
  text: string | null;
  mediaId: string | null;
  at: string;
}

export type SendResult =
  /** The connector delivered it. */
  | { kind: "sent"; externalId: string }
  /** The connector cannot send: the owner copies/shares the content themselves. */
  | { kind: "handoff"; instructions: string; text?: string; mediaId?: string };

export interface Connector {
  readonly id: string;
  readonly displayName: string;
  readonly capabilities: ConnectorCapabilities;
  authState(): ConnectorAuthState;
  listConversations(): Promise<ConnectorConversation[]>;
  listMessages(conversationId: string, opts?: { limit?: number; before?: string }): Promise<ConnectorMessage[]>;
  fetchMedia(mediaRef: string): Promise<{ path: string; mime: string } | null>;
  sendText(conversationId: string, text: string): Promise<SendResult>;
  sendAudio(conversationId: string, mediaId: string): Promise<SendResult>;
}
