import Foundation

/// A spool to be created together with what is on it right now.
public struct NewSpool: Sendable, Hashable {
    public var spool: Spool
    public var remaining: Grams
    public init(_ spool: Spool, remaining: Grams? = nil) {
        self.spool = spool
        self.remaining = remaining ?? spool.originalNetWeight
    }
}

extension InventoryStore {
    // MARK: - Spools

    @discardableResult
    public func addSpool(_ new: NewSpool, photo: Data? = nil) throws -> Spool {
        try database.transaction {
            var spool = new.spool
            try validate(spool)
            guard new.remaining >= .zero else {
                throw InventoryError.invalid("Remaining weight cannot be negative.")
            }
            if spool.code.isEmpty { spool.code = try unusedCode() }
            spool.addedPartUsed = new.remaining != spool.originalNetWeight
            try database.query(
                "INSERT INTO spools(id, code, data) VALUES (?, ?, ?)",
                [.uuid(spool.id), .text(spool.code), try encode(spool)])
            try post(
                LedgerEntry(
                    spoolID: spool.id, kind: .initial, delta: new.remaining, basis: .declared,
                    date: spool.createdAt),
                key: "initial:\(spool.id)")
            if let photo { try setPhoto(photo, for: spool.id) }
            return spool
        }
    }

    /// Edits descriptive fields only. Weight changes go through the ledger.
    public func updateSpool(_ spool: Spool) throws {
        try database.transaction {
            let existing = try storedSpool(spool.id)
            var updated = spool
            try validate(updated)
            updated.code = existing.code
            updated.createdAt = existing.createdAt
            updated.isVoided = existing.isVoided
            updated.importBatchID = existing.importBatchID
            updated.addedPartUsed = existing.addedPartUsed
            try write(updated)
        }
    }

    public func setArchived(_ archived: Bool, spoolID: UUID) throws {
        try database.transaction {
            var spool = try storedSpool(spoolID)
            spool.isArchived = archived
            try write(spool)
        }
    }

    /// Removes a spool from inventory while keeping its history.
    public func voidSpool(_ spoolID: UUID, reason: String = "Removed") throws {
        try database.transaction {
            var spool = try storedSpool(spoolID)
            guard !spool.isVoided else { return }
            let remaining = try balance(spoolID)
            try post(
                LedgerEntry(spoolID: spoolID, kind: .correction, delta: -remaining, basis: .declared, note: reason),
                key: "void:\(spoolID)")
            spool.isVoided = true
            try write(spool)
        }
    }

    public func setPhoto(_ data: Data?, for spoolID: UUID) throws {
        if let data {
            try database.query(
                "INSERT INTO photos(spool_id, data) VALUES (?, ?) ON CONFLICT(spool_id) DO UPDATE SET data = excluded.data",
                [.uuid(spoolID), .blob(data)])
        } else {
            try database.query("DELETE FROM photos WHERE spool_id = ?", [.uuid(spoolID)])
        }
    }

    public func photo(for spoolID: UUID) throws -> Data? {
        try database.scalar("SELECT data FROM photos WHERE spool_id = ?", [.uuid(spoolID)]).blob
    }

    // MARK: - Ledger

    public func balance(_ spoolID: UUID) throws -> Grams {
        let sum = try database.scalar(
            "SELECT COALESCE(SUM(delta_mg), 0) FROM ledger WHERE spool_id = ?", [.uuid(spoolID)])
        return Grams(milligrams: sum.int ?? 0)
    }

    /// Adds or removes filament outside of a print job.
    public func adjust(
        spoolID: UUID, kind: LedgerKind, delta: Grams, basis: Basis = .declared, note: String = "",
        date: Date = Date(), requestID: UUID = UUID()
    ) throws {
        guard [.manualAdjustment, .maintenance, .waste, .correction].contains(kind) else {
            throw InventoryError.invalid("That entry type cannot be added by hand.")
        }
        guard delta != .zero else { throw InventoryError.invalid("Enter an amount other than zero.") }
        if kind.isConsumption && delta > .zero {
            throw InventoryError.invalid("Purging and waste can only remove filament.")
        }
        try database.transaction {
            // The same request arriving twice (a double click) is recorded once.
            let key = "adjust:\(requestID)"
            guard try database.scalar("SELECT count(*) FROM ledger WHERE idempotency_key = ?", [.text(key)]).int == 0
            else { return }
            let spool = try liveSpool(spoolID)
            try requireAvailable(-delta, in: spool)
            try post(
                LedgerEntry(spoolID: spoolID, kind: kind, delta: delta, basis: basis, date: date, note: note),
                key: key)
        }
    }

    /// Sets remaining weight to `target` by recording the difference.
    public func setRemaining(spoolID: UUID, to target: Grams, note: String = "") throws {
        guard target >= .zero else { throw InventoryError.invalid("Remaining weight cannot be negative.") }
        try database.transaction {
            _ = try liveSpool(spoolID)
            let delta = target - (try balance(spoolID))
            try post(
                LedgerEntry(spoolID: spoolID, kind: .stockCount, delta: delta, basis: .declared, note: note),
                key: "adjust:\(UUID())")
        }
    }

    /// Reconciles against a scale reading of the whole spool (filament plus empty spool).
    @discardableResult
    public func weigh(spoolID: UUID, gross: Grams, note: String = "", date: Date = Date()) throws -> Grams {
        try database.transaction {
            let spool = try liveSpool(spoolID)
            guard let empty = spool.emptySpoolWeight else {
                throw InventoryError.invalid("Enter the empty spool weight before weighing this spool.")
            }
            let net = gross - empty
            guard net >= .zero else {
                throw InventoryError.invalid(
                    "\(gross.formatted) is lighter than the empty spool (\(empty.formatted)). Check the scale reading.")
            }
            try post(
                LedgerEntry(
                    spoolID: spoolID, kind: .weighing, delta: net - (try balance(spoolID)), basis: .measured,
                    date: date, note: note, grossWeight: gross),
                key: "weigh:\(UUID())")
            return net
        }
    }

    /// Undoes an entry by appending its opposite; nothing is deleted.
    ///
    /// If the spool was weighed after the original entry, that measurement already reflects what is
    /// physically there, so a second entry keeps the remaining weight where the scale put it.
    public func reverse(entryID: UUID, note: String = "") throws {
        try reverse(entryID: entryID, note: note, reopening: false)
    }

    func reverse(entryID: UUID, note: String, reopening: Bool) throws {
        try database.transaction {
            let rows = try database.query("SELECT seq, data FROM ledger WHERE id = ?", [.uuid(entryID)])
            guard let row = rows.first, let sequence = row[0].int else {
                throw InventoryError.notFound("The ledger entry")
            }
            let entry = try decode(LedgerEntry.self, row[1])
            guard entry.kind != .initial else {
                throw InventoryError.invalid("Initial inventory cannot be reversed. Correct the remaining weight instead.")
            }
            guard entry.reversesID == nil else { throw InventoryError.invalid("A reversal cannot itself be reversed.") }
            let reversed = try database.scalar("SELECT count(*) FROM ledger WHERE reverses_id = ?", [.uuid(entryID)])
            guard reversed.int == 0 else { throw InventoryError.alreadyReversed }
            // A print's deductions are undone together, by reopening it, so its state stays truthful.
            guard reopening || entry.executionID == nil else {
                throw InventoryError.invalid("Undo this from Print History, which reopens the print.")
            }
            let spool = try storedSpool(entry.spoolID)
            if entry.kind.isCount {
                // Anything recorded since that still stands was worked out from this count.
                let dependent = try database.scalar(
                    """
                    SELECT count(*) FROM ledger e WHERE e.spool_id = ? AND e.seq > ? AND e.reverses_id IS NULL
                    AND NOT EXISTS (SELECT 1 FROM ledger r WHERE r.reverses_id = e.id)
                    """, [.uuid(entry.spoolID), .int(sequence)])
                guard dependent.int == 0 else {
                    throw InventoryError.invalid(
                        "Later records depend on this count, so it cannot be undone. Weigh the spool or set the remaining weight again.")
                }
            }

            // Removing a spool is itself a count: zero.
            let weighedSince = try database.scalar(
                """
                SELECT count(*) FROM ledger w WHERE w.spool_id = ? AND w.kind IN ('weighing', 'stockCount') AND w.seq > ?
                AND NOT EXISTS (SELECT 1 FROM ledger r WHERE r.reverses_id = w.id)
                """, [.uuid(entry.spoolID), .int(sequence)]
            ).int != 0
            let superseded = weighedSince || spool.isVoided

            var postings: [(LedgerEntry, String)] = [
                (
                    LedgerEntry(
                        spoolID: entry.spoolID, kind: .correction, delta: -entry.delta, basis: entry.basis,
                        note: note.isEmpty ? "Reversed: \(entry.kind.title)" : note,
                        executionID: entry.executionID, tool: entry.tool, reversesID: entry.id),
                    "reverse:\(entry.id)"
                )
            ]
            if superseded {
                postings.append(
                    (
                        LedgerEntry(
                            spoolID: entry.spoolID, kind: .correction, delta: entry.delta, basis: .measured,
                            note: spool.isVoided ? "Spool already removed" : "Kept the weighed amount"),
                        "keep-weighed:\(entry.id)"
                    ))
            } else {
                try requireAvailable(entry.delta, in: spool)
            }
            // Additions first so the balance never dips below zero part-way through.
            for (posting, key) in postings.sorted(by: { $0.0.delta > $1.0.delta }) {
                try post(posting, key: key)
            }
        }
    }

    // MARK: - Internals

    func post(_ entry: LedgerEntry, key: String) throws {
        try database.query(
            """
            INSERT INTO ledger(id, spool_id, kind, delta_mg, execution_id, reverses_id, idempotency_key, data)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .uuid(entry.id), .uuid(entry.spoolID), .text(entry.kind.rawValue), .int(entry.delta.milligrams),
                .uuid(entry.executionID), .uuid(entry.reversesID), .text(key), try encode(entry),
            ])
    }

    func storedSpool(_ id: UUID) throws -> Spool {
        try record(Spool.self, from: "spools", id: id, named: "The spool")
    }

    /// A spool that may still receive ledger entries.
    func liveSpool(_ id: UUID) throws -> Spool {
        let spool = try storedSpool(id)
        guard !spool.isVoided else {
            throw InventoryError.invalid("\(spool.displayName) was removed from inventory.")
        }
        return spool
    }

    func requireAvailable(_ amount: Grams, in spool: Spool) throws {
        let available = try balance(spool.id)
        if amount > available {
            throw InventoryError.insufficient(spool: spool.displayName, needed: amount, available: available)
        }
    }

    private func write(_ spool: Spool) throws {
        try database.query("UPDATE spools SET data = ? WHERE id = ?", [try encode(spool), .uuid(spool.id)])
    }

    private func validate(_ spool: Spool) throws {
        if spool.material.trimmingCharacters(in: .whitespaces).isEmpty {
            throw InventoryError.invalid("Choose a material.")
        }
        if spool.originalNetWeight <= .zero {
            throw InventoryError.invalid("Original net weight must be more than zero.")
        }
        if let empty = spool.emptySpoolWeight, empty < .zero {
            throw InventoryError.invalid("Empty spool weight cannot be negative.")
        }
        if let price = spool.purchasePrice, price < 0 {
            throw InventoryError.invalid("Price cannot be negative.")
        }
        if !(spool.diameterMM > 0 && spool.diameterMM < 10) {
            throw InventoryError.invalid("Enter a filament diameter such as 1.75 or 2.85 mm.")
        }
    }

    /// Unambiguous characters only, so codes can be read off a label and typed.
    private func unusedCode() throws -> String {
        let alphabet = Array("23456789ABCDEFGHJKMNPQRSTVWXYZ")
        while true {
            let code = "SS-" + String((0..<6).map { _ in alphabet.randomElement()! })
            let used = try database.scalar("SELECT count(*) FROM spools WHERE code = ?", [.text(code)])
            if used.int == 0 { return code }
        }
    }

    // MARK: - Spreadsheet import

    /// Adds every spool or none of them.
    @discardableResult
    public func importSpools(_ spools: [NewSpool], fileName: String) throws -> ImportBatch {
        try database.transaction {
            let batch = ImportBatch(fileName: fileName, spoolCount: spools.count)
            for var new in spools {
                new.spool.importBatchID = batch.id
                try addSpool(new)
            }
            try database.query(
                "INSERT INTO import_batches(id, data) VALUES (?, ?)", [.uuid(batch.id), try encode(batch)])
            return batch
        }
    }

    /// Removes the batch's untouched spools. Spools used since the import are kept and returned.
    @discardableResult
    public func rollbackImport(_ batchID: UUID) throws -> [Spool] {
        try database.transaction {
            var batch = try record(ImportBatch.self, from: "import_batches", id: batchID, named: "The import")
            guard batch.rolledBackAt == nil else { throw InventoryError.invalid("That import was already undone.") }
            var kept: [Spool] = []
            let spools = try database.query("SELECT data FROM spools").map { try decode(Spool.self, $0[0]) }
            for spool in spools where spool.importBatchID == batchID && !spool.isVoided {
                let entries = try database.scalar("SELECT count(*) FROM ledger WHERE spool_id = ?", [.uuid(spool.id)])
                if entries.int == 1 {
                    try voidSpool(spool.id, reason: "Import undone")
                } else {
                    kept.append(spool)
                }
            }
            batch.rolledBackAt = Date()
            try database.query(
                "UPDATE import_batches SET data = ? WHERE id = ?", [try encode(batch), .uuid(batchID)])
            return kept
        }
    }
}
