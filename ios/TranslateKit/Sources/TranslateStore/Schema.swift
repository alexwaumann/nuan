import GRDB

/// Database schema. Messages carry `pendingInputPath` (a shared-in file waiting to be ingested),
/// `pendingRenderJSON` (a render request waiting to run), the server job ids of the understand and
/// render stages, and the lease columns. Column names are
/// the camelCase model field names. Add new migrations at the end; never edit a shipped one.
enum Schema {
    static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE settings (
                  id INTEGER PRIMARY KEY,
                  json TEXT NOT NULL
                );
                CREATE TABLE contacts (
                  id TEXT PRIMARY KEY,
                  json TEXT NOT NULL,
                  createdAt TEXT NOT NULL
                );
                CREATE TABLE messages (
                  id TEXT PRIMARY KEY,
                  contactId TEXT,
                  direction TEXT NOT NULL,
                  sourceLang TEXT NOT NULL,
                  targetLang TEXT NOT NULL,
                  inputKind TEXT NOT NULL,
                  inputText TEXT,
                  audioMediaId TEXT,
                  pendingInputPath TEXT,
                  status TEXT NOT NULL,
                  error TEXT,
                  intentJSON TEXT,
                  intentEdited INTEGER NOT NULL DEFAULT 0,
                  pendingRenderJSON TEXT,
                  leaseOwner TEXT,
                  leaseUntil DOUBLE,
                  resumeCount INTEGER NOT NULL DEFAULT 0,
                  createdAt TEXT NOT NULL,
                  updatedAt TEXT NOT NULL
                );
                CREATE INDEX messages_contact_created ON messages (contactId, createdAt, id);
                CREATE INDEX messages_created ON messages (createdAt, id);
                CREATE TABLE renders (
                  id TEXT PRIMARY KEY,
                  messageId TEXT NOT NULL,
                  json TEXT NOT NULL,
                  createdAt TEXT NOT NULL
                );
                CREATE INDEX renders_message ON renders (messageId);
                CREATE TABLE media (
                  id TEXT PRIMARY KEY,
                  file TEXT NOT NULL,
                  mime TEXT NOT NULL,
                  kind TEXT NOT NULL,
                  size INTEGER NOT NULL,
                  messageId TEXT,
                  createdAt TEXT NOT NULL,
                  purgedAt TEXT
                );
                CREATE INDEX media_message ON media (messageId);
                CREATE TABLE modelOverrides (
                  id INTEGER PRIMARY KEY CHECK (id = 1),
                  reasoning TEXT,
                  reasoningSmart TEXT,
                  tts TEXT
                );
                """)
        }
        m.registerMigration("v2-voicePreferences") { db in
            try db.execute(sql: """
                CREATE TABLE voicePreferences (
                  id INTEGER PRIMARY KEY CHECK (id = 1),
                  provider TEXT NOT NULL DEFAULT 'gemini',
                  elevenLabsVoiceId TEXT,
                  elevenLabsVoiceName TEXT,
                  elevenLabsModel TEXT
                );
                """)
        }
        // Hosted jobs: the server job each stage is attached to, stored before the job is sent so a
        // retried request never creates a second job. Model ids are pinned by the server now.
        m.registerMigration("v3-hostedJobs") { db in
            try db.execute(sql: """
                ALTER TABLE messages ADD COLUMN understandJobId TEXT;
                ALTER TABLE messages ADD COLUMN renderJobId TEXT;
                DROP TABLE modelOverrides;
                """)
        }
        return m
    }

    /// Tables whose changes are pinged to the other process.
    static let tables = ["settings", "contacts", "messages", "renders", "media", "voicePreferences"]
}
