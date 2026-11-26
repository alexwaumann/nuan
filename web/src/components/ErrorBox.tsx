import { Icon } from "./Icon";

export function ErrorBox({ error, onRetry, retryLabel = "Try again", busy }: { error: string; onRetry?: () => void; retryLabel?: string; busy?: boolean }) {
  return (
    <div className="error-box" role="alert">
      <Icon name="warning" className="error-icon" />
      <p className="error-text">{error}</p>
      {onRetry && (
        <button type="button" className="btn btn-small" onClick={onRetry} disabled={busy}>
          {retryLabel}
        </button>
      )}
    </div>
  );
}
