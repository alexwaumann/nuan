import type { MediaStore } from "../media/store.js";
import type { Store } from "../store.js";
import { ManualConnector } from "./manual.js";
import type { Connector } from "./types.js";

export type { Connector } from "./types.js";

export class ConnectorRegistry {
  private readonly byId = new Map<string, Connector>();
  constructor(connectors: Connector[]) {
    for (const c of connectors) this.byId.set(c.id, c);
  }
  get(id: string) {
    return this.byId.get(id);
  }
  list() {
    return [...this.byId.values()];
  }
  /** Shape reported in /api/config. */
  describe() {
    return this.list().map((c) => ({
      id: c.id,
      displayName: c.displayName,
      capabilities: { ...c.capabilities, auth: c.authState() } as Record<string, unknown>,
    }));
  }
}

export const DEFAULT_CONNECTOR_ID = "manual";

export function createConnectors(store: Store, media: MediaStore) {
  return new ConnectorRegistry([new ManualConnector(store, media)]);
}
