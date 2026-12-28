/// Forward-only migrations. `PRAGMA user_version` records how many have been applied.
/// Never edit a shipped migration; append a new one.
enum Schema {
    /// "SSPL"
    static let applicationID: Int64 = 0x5353_504C

    static let migrations: [String] = [
        // 1
        """
        CREATE TABLE spools(id TEXT PRIMARY KEY, code TEXT NOT NULL UNIQUE, data BLOB NOT NULL);
        CREATE TABLE photos(spool_id TEXT PRIMARY KEY REFERENCES spools(id), data BLOB NOT NULL);
        CREATE TABLE jobs(id TEXT PRIMARY KEY, file_hash TEXT UNIQUE, data BLOB NOT NULL);
        CREATE TABLE executions(id TEXT PRIMARY KEY, job_id TEXT NOT NULL REFERENCES jobs(id), data BLOB NOT NULL);
        CREATE TABLE ledger(
            seq INTEGER PRIMARY KEY AUTOINCREMENT,
            id TEXT NOT NULL UNIQUE,
            spool_id TEXT NOT NULL REFERENCES spools(id),
            kind TEXT NOT NULL,
            delta_mg INTEGER NOT NULL,
            execution_id TEXT REFERENCES executions(id),
            reverses_id TEXT UNIQUE REFERENCES ledger(id),
            idempotency_key TEXT NOT NULL UNIQUE,
            data BLOB NOT NULL
        );
        CREATE INDEX ledger_spool ON ledger(spool_id);
        CREATE UNIQUE INDEX ledger_one_initial ON ledger(spool_id) WHERE kind = 'initial';
        CREATE TRIGGER ledger_no_update BEFORE UPDATE ON ledger
            BEGIN SELECT RAISE(ABORT, 'ledger is append-only'); END;
        CREATE TRIGGER ledger_no_delete BEFORE DELETE ON ledger
            BEGIN SELECT RAISE(ABORT, 'ledger is append-only'); END;
        CREATE TRIGGER ledger_never_negative AFTER INSERT ON ledger
            WHEN (SELECT SUM(delta_mg) FROM ledger WHERE spool_id = NEW.spool_id) < 0
            BEGIN SELECT RAISE(ABORT, 'inventory cannot be negative'); END;
        CREATE TABLE printers(id TEXT PRIMARY KEY, data BLOB NOT NULL);
        CREATE TABLE settings(id INTEGER PRIMARY KEY CHECK (id = 1), data BLOB NOT NULL);
        """,
        // 2: spreadsheet import history, so an import can be rolled back.
        """
        CREATE TABLE import_batches(id TEXT PRIMARY KEY, data BLOB NOT NULL);
        """,
        // 3: no table change. Marks that the ledger may hold kinds older versions cannot read.
        "SELECT 1",
        // 4: no table change. Older versions would show deleted prints as finished ones.
        "SELECT 1",
    ]
}
