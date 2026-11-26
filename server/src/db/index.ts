import fs from "node:fs";
import path from "node:path";
import Database from "better-sqlite3";
import { drizzle, type BetterSQLite3Database } from "drizzle-orm/better-sqlite3";
import * as schema from "./schema.js";

export type Db = BetterSQLite3Database<typeof schema>;

export function openDb(dataDir: string): { db: Db; sqlite: Database.Database } {
  fs.mkdirSync(dataDir, { recursive: true });
  const sqlite = new Database(path.join(dataDir, "app.db"));
  sqlite.pragma("journal_mode = WAL");
  sqlite.pragma("foreign_keys = ON");
  sqlite.exec(schema.DDL);
  return { db: drizzle(sqlite, { schema }), sqlite };
}

export function openMemoryDb(): { db: Db; sqlite: Database.Database } {
  const sqlite = new Database(":memory:");
  sqlite.exec(schema.DDL);
  return { db: drizzle(sqlite, { schema }), sqlite };
}

export { schema };
