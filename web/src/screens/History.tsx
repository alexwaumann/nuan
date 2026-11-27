import { type Message, messagePath } from "@translate/shared";
import { useState } from "react";
import { ErrorBox } from "../components/ErrorBox";
import { Icon } from "../components/Icon";
import { ContactSelect } from "../components/Pickers";
import { api, errorText } from "../lib/api";
import { messageSummary, relativeTime } from "../lib/format";
import { useAsync, useTick } from "../lib/hooks";
import { STATUS_LABEL } from "../lib/progress";
import { Link, navigate } from "../lib/router";

const PAGE = 30;

export function History({ query }: { query: URLSearchParams }) {
  const contactId = query.get("contactId");
  const contacts = useAsync(() => api.contacts(), []);
  const list = useAsync(() => api.listMessages({ contactId, limit: PAGE }), [contactId]);
  const [more, setMore] = useState<{ busy: boolean; done: boolean; error: string | null }>({ busy: false, done: false, error: null });
  const [confirming, setConfirming] = useState<string | null>(null);
  const [deleting, setDeleting] = useState<string | null>(null);
  const [deleteError, setDeleteError] = useState<string | null>(null);
  const now = useTick(60_000);

  const items = list.data?.items ?? [];
  const contactName = (id: string | null) => contacts.data?.items.find((c) => c.id === id)?.name;

  const loadMore = async () => {
    const last = items[items.length - 1];
    if (!last) return;
    setMore({ busy: true, done: false, error: null });
    try {
      const page = await api.listMessages({ contactId, limit: PAGE, before: last.createdAt });
      const seen = new Set(items.map((m) => m.id));
      const fresh = page.items.filter((m) => !seen.has(m.id));
      list.setData((prev) => ({ items: [...(prev?.items ?? []), ...fresh] }));
      setMore({ busy: false, done: page.items.length < PAGE || fresh.length === 0, error: null });
    } catch (err) {
      setMore({ busy: false, done: false, error: errorText(err) });
    }
  };

  const remove = async (m: Message) => {
    setDeleting(m.id);
    setDeleteError(null);
    try {
      await api.deleteMessage(m.id);
      list.setData((prev) => ({ items: (prev?.items ?? []).filter((x) => x.id !== m.id) }));
      setConfirming(null);
    } catch (err) {
      setDeleteError(errorText(err));
    } finally {
      setDeleting(null);
    }
  };

  return (
    <main className="page">
      <header className="page-head">
        <h1 className="page-title">History</h1>
      </header>

      {(contacts.data?.items.length ?? 0) > 0 && (
        <div className="field">
          <label className="label" htmlFor="filter">
            Show
          </label>
          <ContactSelect
            id="filter"
            contacts={contacts.data!.items}
            value={contactId}
            emptyLabel="Everyone"
            onChange={(id) => navigate(id ? `/history?contactId=${encodeURIComponent(id)}` : "/history", { replace: true })}
          />
        </div>
      )}

      {list.status === "error" && <ErrorBox error={list.error} onRetry={list.reload} />}
      {deleteError && <ErrorBox error={deleteError} />}

      {list.status === "loading" && !list.data && (
        <div className="boot" aria-busy="true">
          <div className="spinner" aria-hidden="true" />
        </div>
      )}

      {list.data && items.length === 0 && (
        <div className="empty">
          <p className="empty-title">{contactId ? "Nothing with this person yet" : "No messages yet"}</p>
          <p className="muted">Messages you understand or reply to will be kept here.</p>
          <Link to="/" className="btn btn-primary">
            Start one
          </Link>
        </div>
      )}

      {items.length > 0 && (
        <ul className="history">
          {items.map((m) => {
            const name = contactName(m.contactId);
            return (
              <li key={m.id} className="history-item">
                <Link to={messagePath(m.id)} className="history-link">
                  <span className={`dir-badge dir-${m.direction}`} aria-label={m.direction === "reply" ? "Your reply" : "Their message"}>
                    <Icon name={m.direction === "reply" ? "reply" : m.inputKind === "text" ? "text" : "audio"} size={16} />
                  </span>
                  <span className="history-body">
                    <span className="history-meta">
                      <span className="history-who">{m.direction === "reply" ? (name ? `To ${name}` : "Reply") : name ? `From ${name}` : "Message"}</span>
                      <time dateTime={m.createdAt}>{relativeTime(m.createdAt, now)}</time>
                    </span>
                    <span className="history-summary clamp-2" lang={m.intent?.gist ? undefined : m.direction === "reply" && m.renders[0] ? m.targetLang : undefined}>
                      {messageSummary(m)}
                    </span>
                    {m.status !== "ready" && <span className={`status status-${m.status}`}>{STATUS_LABEL[m.status]}</span>}
                  </span>
                </Link>
                {confirming === m.id ? (
                  <div className="confirm-row" role="group" aria-label="Confirm delete">
                    <span>{m.audioMediaId || m.renders.some((r) => r.audioMediaId) ? "Delete this message and its audio?" : "Delete this message?"}</span>
                    <button type="button" className="btn btn-small btn-ghost" onClick={() => setConfirming(null)} disabled={deleting === m.id}>
                      Keep
                    </button>
                    <button type="button" className="btn btn-small btn-danger" onClick={() => remove(m)} disabled={deleting === m.id}>
                      {deleting === m.id ? "Deleting…" : "Delete"}
                    </button>
                  </div>
                ) : (
                  <button type="button" className="icon-btn history-delete" aria-label="Delete message" onClick={() => setConfirming(m.id)}>
                    <Icon name="trash" size={18} />
                  </button>
                )}
              </li>
            );
          })}
        </ul>
      )}

      {items.length >= PAGE && !more.done && (
        <div className="center">
          {more.error && <ErrorBox error={more.error} onRetry={loadMore} />}
          <button type="button" className="btn btn-ghost" onClick={loadMore} disabled={more.busy}>
            {more.busy ? "Loading…" : "Show older"}
          </button>
        </div>
      )}
    </main>
  );
}
