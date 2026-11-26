import {
  AppConfig,
  Contact,
  type ContactInput,
  type CreateMessageBody,
  type IntentPatch,
  Message,
  Render,
  type RenderRequest,
  Settings,
} from "@translate/shared";
import { z } from "zod";

/** A failed request, with the server's error text when it sent one. */
export class ApiError extends Error {
  constructor(
    message: string,
    readonly status: number,
    readonly kind: "http" | "network" | "parse" | "aborted" = "http",
  ) {
    super(message);
    this.name = "ApiError";
  }
}

/** Human-readable summary of a schema mismatch, naming the first few paths. */
export function describeSchemaError(error: z.ZodError, what: string): string {
  const parts = error.issues.slice(0, 3).map((i) => `${i.path.length ? i.path.join(".") : "(root)"}: ${i.message}`);
  const more = error.issues.length > 3 ? ` (+${error.issues.length - 3} more)` : "";
  return `The server's ${what} wasn't in the expected shape — ${parts.join("; ")}${more}`;
}

/** Validate data against a schema, throwing an ApiError("parse") that says what didn't match. */
export function parseWith<T>(schema: z.ZodType<T>, data: unknown, what: string): T {
  const result = schema.safeParse(data);
  if (!result.success) throw new ApiError(describeSchemaError(result.error, what), 200, "parse");
  return result.data;
}

/** Extract the error message from a non-2xx response body (JSON `{ error }`, or plain text). */
export function errorMessageFromBody(status: number, bodyText: string): string {
  const trimmed = bodyText.trim();
  if (trimmed) {
    try {
      const json: unknown = JSON.parse(trimmed);
      if (json && typeof json === "object" && "error" in json) {
        const e = (json as { error: unknown }).error;
        if (typeof e === "string" && e.trim()) return e;
        if (e && typeof e === "object" && "message" in e && typeof (e as { message: unknown }).message === "string") {
          return (e as { message: string }).message;
        }
      }
    } catch {
      // not JSON
    }
    if (trimmed.length <= 300 && !trimmed.startsWith("<")) return trimmed;
  }
  if (status === 401 || status === 403) return "Not authorized to reach the server.";
  if (status === 404) return "Not found.";
  if (status === 413) return "That file is too large for the server.";
  if (status >= 500) return `The server had a problem (${status}).`;
  return `Request failed (${status}).`;
}

async function request<T>(schema: z.ZodType<T>, what: string, url: string, init: RequestInit = {}): Promise<T> {
  let res: Response;
  try {
    res = await fetch(url, {
      ...init,
      headers: { Accept: "application/json", ...(init.body && typeof init.body === "string" ? { "Content-Type": "application/json" } : {}), ...init.headers },
    });
  } catch (err) {
    if (err instanceof DOMException && err.name === "AbortError") throw new ApiError("Cancelled.", 0, "aborted");
    throw new ApiError("Couldn't reach the server. Check your connection.", 0, "network");
  }
  const text = await res.text().catch(() => "");
  if (!res.ok) throw new ApiError(errorMessageFromBody(res.status, text), res.status, "http");
  let data: unknown;
  try {
    data = text ? JSON.parse(text) : null;
  } catch {
    throw new ApiError(`The server's ${what} wasn't valid JSON.`, res.status, "parse");
  }
  return parseWith(schema, data, what);
}

const json = (body: unknown) => JSON.stringify(body);
const Ok = z.unknown();
const MessageList = z.object({ items: z.array(Message) });
const ContactList = z.object({ items: z.array(Contact) });

export const api = {
  config: () => request(AppConfig, "configuration", "/api/config"),
  saveSettings: (patch: Partial<Settings>) => request(Settings, "settings", "/api/settings", { method: "PUT", body: json(patch) }),

  listMessages: (q: { contactId?: string | null; limit?: number; before?: string } = {}) => {
    const p = new URLSearchParams();
    if (q.contactId) p.set("contactId", q.contactId);
    if (q.limit) p.set("limit", String(q.limit));
    if (q.before) p.set("before", q.before);
    const qs = p.toString();
    return request(MessageList, "message list", `/api/messages${qs ? `?${qs}` : ""}`);
  },
  message: (id: string, signal?: AbortSignal) => request(Message, "message", `/api/messages/${encodeURIComponent(id)}`, { signal }),
  createTextMessage: (body: CreateMessageBody) => request(Message, "new message", "/api/messages", { method: "POST", body: json(body) }),
  patchIntent: (id: string, patch: IntentPatch) =>
    request(Message, "message", `/api/messages/${encodeURIComponent(id)}/intent`, { method: "PATCH", body: json(patch) }),
  reunderstand: (id: string, smart: boolean) =>
    request(Message, "message", `/api/messages/${encodeURIComponent(id)}/reunderstand`, { method: "POST", body: json({ smart }) }),
  render: (id: string, req: RenderRequest) =>
    request(Render, "rendering", `/api/messages/${encodeURIComponent(id)}/renders`, { method: "POST", body: json(req) }),
  deleteMessage: (id: string) => request(Ok, "response", `/api/messages/${encodeURIComponent(id)}`, { method: "DELETE" }),

  contacts: () => request(ContactList, "contact list", "/api/contacts"),
  createContact: (c: ContactInput) => request(Contact, "contact", "/api/contacts", { method: "POST", body: json(c) }),
  updateContact: (id: string, c: Partial<ContactInput>) =>
    request(Contact, "contact", `/api/contacts/${encodeURIComponent(id)}`, { method: "PUT", body: json(c) }),
  deleteContact: (id: string) => request(Ok, "response", `/api/contacts/${encodeURIComponent(id)}`, { method: "DELETE" }),
};

/** Multipart fields for POST /api/messages with a file. Booleans become "true"/"false"; undefined is omitted. */
export function messageFormFields(body: CreateMessageBody): [string, string][] {
  const out: [string, string][] = [];
  for (const [k, v] of Object.entries(body)) {
    if (v === undefined || v === null) continue;
    out.push([k, typeof v === "boolean" ? (v ? "true" : "false") : String(v)]);
  }
  return out;
}

export type UploadProgress = { loaded: number; total: number; fraction: number | null; phase: "uploading" | "processing" };

/**
 * POST a message with a file as multipart, reporting upload progress (XHR, because fetch has no upload
 * progress events in Safari). Returns the parsed Message.
 */
export function uploadMessage(
  body: CreateMessageBody,
  file: File,
  onProgress: (p: UploadProgress) => void,
  signal?: AbortSignal,
): Promise<Message> {
  return new Promise((resolve, reject) => {
    const form = new FormData();
    for (const [k, v] of messageFormFields(body)) form.append(k, v);
    form.append("file", file, file.name);

    const xhr = new XMLHttpRequest();
    xhr.open("POST", "/api/messages");
    xhr.setRequestHeader("Accept", "application/json");
    xhr.upload.onprogress = (e) => {
      const total = e.lengthComputable ? e.total : file.size;
      const fraction = total > 0 ? Math.min(1, e.loaded / total) : null;
      onProgress({ loaded: e.loaded, total, fraction, phase: fraction !== null && fraction >= 1 ? "processing" : "uploading" });
    };
    xhr.upload.onload = () => onProgress({ loaded: file.size, total: file.size, fraction: 1, phase: "processing" });
    xhr.onload = () => {
      if (xhr.status < 200 || xhr.status >= 300) {
        reject(new ApiError(errorMessageFromBody(xhr.status, xhr.responseText), xhr.status, "http"));
        return;
      }
      try {
        resolve(parseWith(Message, JSON.parse(xhr.responseText), "new message"));
      } catch (err) {
        reject(err instanceof ApiError ? err : new ApiError("The server's reply wasn't valid JSON.", xhr.status, "parse"));
      }
    };
    xhr.onerror = () => reject(new ApiError("The upload failed. Check your connection and try again.", 0, "network"));
    xhr.onabort = () => reject(new ApiError("Upload cancelled.", 0, "aborted"));
    if (signal) {
      if (signal.aborted) {
        reject(new ApiError("Upload cancelled.", 0, "aborted"));
        return;
      }
      signal.addEventListener("abort", () => xhr.abort(), { once: true });
    }
    onProgress({ loaded: 0, total: file.size, fraction: 0, phase: "uploading" });
    xhr.send(form);
  });
}

export function errorText(err: unknown): string {
  if (err instanceof ApiError) return err.message;
  if (err instanceof Error) return err.message;
  return "Something went wrong.";
}
