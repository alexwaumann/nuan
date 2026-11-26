import type { AppConfig, Settings } from "@translate/shared";
import { createContext, type ReactNode, useCallback, useContext } from "react";
import { api } from "./api";
import { useAsync } from "./hooks";
import { ErrorBox } from "../components/ErrorBox";

type ConfigCtx = {
  config: AppConfig;
  /** Replace settings locally after a successful save. */
  setSettings: (s: Settings) => void;
  reload: () => void;
};

const Ctx = createContext<ConfigCtx | null>(null);

export function ConfigProvider({ children }: { children: ReactNode }) {
  const state = useAsync(() => api.config(), []);
  const { setData } = state;
  const setSettings = useCallback((s: Settings) => setData((prev) => ({ ...prev!, settings: s })), [setData]);

  if (!state.data) {
    if (state.status === "error") {
      return (
        <main className="page">
          <div className="boot">
            <h1 className="boot-title">Can't load the app</h1>
            <ErrorBox error={state.error} onRetry={state.reload} />
          </div>
        </main>
      );
    }
    return (
      <main className="page">
        <div className="boot" aria-busy="true">
          <div className="spinner" aria-hidden="true" />
          <p className="muted">Loading…</p>
        </div>
      </main>
    );
  }
  return <Ctx.Provider value={{ config: state.data, setSettings, reload: state.reload }}>{children}</Ctx.Provider>;
}

export function useConfig(): ConfigCtx {
  const c = useContext(Ctx);
  if (!c) throw new Error("useConfig outside ConfigProvider");
  return c;
}
