import { serve } from "@hono/node-server";
import { loadEnv } from "./config.js";
import { createConnectors } from "./connectors/index.js";
import { openDb } from "./db/index.js";
import { createApp } from "./http/app.js";
import { MediaStore } from "./media/store.js";
import { Pipeline } from "./pipeline/index.js";
import { createProviders } from "./providers/index.js";
import { Store } from "./store.js";

const SWEEP_INTERVAL_MS = 60 * 60 * 1000;

export function createServerContext(env = loadEnv()) {
  const { db, sqlite } = openDb(env.dataDir);
  const store = new Store(db);
  const media = new MediaStore(env.dataDir, store);
  const pipeline = new Pipeline(store, media, createProviders(env));
  const connectors = createConnectors(store, media);
  const app = createApp({ env, store, media, pipeline, connectors });
  return { env, store, media, pipeline, connectors, app, sqlite };
}

async function main() {
  const ctx = createServerContext();
  const { env, store, media, pipeline } = ctx;

  pipeline.recoverInterrupted();
  await media.clearTransient();
  const sweep = async () => {
    try {
      const n = await media.sweep(store.getSettings().retentionDays);
      if (n) console.log(`[retention] removed ${n} media file(s)`);
    } catch (err) {
      console.warn("[retention] sweep failed:", (err as Error).message);
    }
  };
  await sweep();
  setInterval(sweep, SWEEP_INTERVAL_MS).unref();

  const server = serve({ fetch: ctx.app.fetch, hostname: env.host, port: env.port }, (info) => {
    console.log(`[server] listening on http://${env.host}:${info.port} (data: ${env.dataDir})`);
  });

  const shutdown = () => {
    server.close();
    ctx.sqlite.close();
    process.exit(0);
  };
  process.on("SIGINT", shutdown);
  process.on("SIGTERM", shutdown);
}

if (import.meta.url === `file://${process.argv[1]}` || process.argv[1]?.endsWith("src/index.ts")) {
  void main();
}
