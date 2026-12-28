import Foundation

public struct JobImportResult: Sendable, Hashable {
    public var job: PrintJob
    /// `nil` when the file was already imported.
    public var execution: PrintExecution?
    public var isDuplicate: Bool { execution == nil }
}

extension InventoryStore {
    /// Records a job. Importing never touches inventory.
    public func addJob(_ job: PrintJob, state: ExecutionState = .imported) throws -> JobImportResult {
        guard !state.isFinished else { throw InventoryError.invalid("New jobs cannot start out finished.") }
        return try database.transaction {
            if let hash = job.fileHash {
                let existing = try database.scalar("SELECT data FROM jobs WHERE file_hash = ?", [.text(hash)])
                if existing.blob != nil {
                    return JobImportResult(job: try decode(PrintJob.self, existing), execution: nil)
                }
            }
            try database.query(
                "INSERT INTO jobs(id, file_hash, data) VALUES (?, ?, ?)",
                [.uuid(job.id), job.fileHash.map { .text($0) } ?? .null, try encode(job)])
            let execution = PrintExecution(jobID: job.id, state: state)
            try insert(execution)
            return JobImportResult(job: job, execution: execution)
        }
    }

    /// A print entered by hand: the job, its spool and (optionally) the deduction, all or nothing.
    /// Recording the same `job` again does nothing.
    ///
    /// `printerID` and `printerJobID` tie it to the printer's report, so the same report is recognised later.
    @discardableResult
    public func recordPrint(
        _ job: PrintJob, spoolID: UUID?, grams: Grams, completed: Bool, coveredByWeighing: Bool? = nil,
        printerID: UUID? = nil, printerJobID: Int? = nil
    ) throws -> PrintExecution? {
        try database.transaction {
            let exists = try database.scalar("SELECT count(*) FROM jobs WHERE id = ?", [.uuid(job.id)])
            guard exists.int == 0, var execution = try addJob(job, state: .planned).execution else {
                return try executions(of: job.id).first
            }
            if printerJobID != nil {
                execution.printerID = printerID
                execution.printerJobID = printerJobID
                try write(execution)
            }
            guard let spoolID else { return execution }
            try assign([ToolAssignment(tool: 0, spoolID: spoolID)], to: execution.id)
            if completed {
                try finish(
                    execution.id, as: .completed,
                    consumption: [
                        Consumption(
                            tool: 0, spoolID: spoolID, grams: grams, basis: .declared,
                            coveredByWeighing: coveredByWeighing)
                    ])
            }
            return try storedExecution(execution.id)
        }
    }

    /// Another physical print of the same file, tracked separately.
    @discardableResult
    public func printAgain(jobID: UUID) throws -> PrintExecution {
        try database.transaction {
            _ = try record(PrintJob.self, from: "jobs", id: jobID, named: "The print job")
            let previous = try executions(of: jobID)
            var execution = PrintExecution(
                jobID: jobID, number: (previous.map(\.number).max() ?? 0) + 1, state: .planned)
            execution.assignments = previous.max { $0.number < $1.number }?.assignments ?? []
            try insert(execution)
            return execution
        }
    }

    public func assign(_ assignments: [ToolAssignment], to executionID: UUID) throws {
        try database.transaction {
            var execution = try storedExecution(executionID)
            guard !execution.state.isFinished else {
                throw InventoryError.invalid("Reopen this print before changing its spools.")
            }
            guard Set(assignments.map(\.tool)).count == assignments.count else {
                throw InventoryError.invalid("Each tool can use only one spool.")
            }
            for assignment in assignments where !execution.assignments.contains(assignment) {
                _ = try liveSpool(assignment.spoolID)
            }
            execution.assignments = assignments.sorted { $0.tool < $1.tool }
            try write(execution)
        }
    }

    /// Moves between unfinished states. Use `finish` to complete, fail or cancel.
    public func setState(_ state: ExecutionState, of executionID: UUID, printerID: UUID? = nil, printerJobID: Int? = nil)
        throws
    {
        try database.transaction {
            var execution = try storedExecution(executionID)
            if execution.state == state {
                if state == .printing, let printerJobID {
                    execution.printerID = printerID
                    execution.printerJobID = printerJobID
                    try write(execution)
                }
                return
            }
            guard !state.isFinished, execution.state.canTransition(to: state) else {
                throw InventoryError.invalidTransition(from: execution.state, to: state)
            }
            execution.state = state
            if state == .printing {
                execution.startedAt = Date()
                execution.printerID = printerID
                execution.printerJobID = printerJobID
            }
            try write(execution)
        }
    }

    /// Records the outcome and deducts the confirmed filament in one transaction.
    ///
    /// Calling it again with the same outcome does nothing, so a double click or a repeated
    /// notification can never deduct twice.
    public func finish(
        _ executionID: UUID, as outcome: ExecutionState, consumption: [Consumption], note: String = "",
        date: Date = Date()
    ) throws {
        guard outcome.isFinished else { throw InventoryError.invalid("Choose completed, failed or canceled.") }
        try database.transaction {
            var execution = try storedExecution(executionID)
            if execution.state == outcome { return }
            guard execution.state.canTransition(to: outcome) else {
                throw InventoryError.invalidTransition(from: execution.state, to: outcome)
            }
            guard Set(consumption.map(\.tool)).count == consumption.count else {
                throw InventoryError.invalid("Each tool can be recorded only once.")
            }
            guard consumption.allSatisfy({ $0.grams >= .zero }) else {
                throw InventoryError.invalid("Filament used cannot be negative.")
            }
            let job = try record(PrintJob.self, from: "jobs", id: execution.jobID, named: "The print job")
            if outcome == .completed {
                let recorded = Set(consumption.map(\.tool))
                let missing = job.metadata.tools.filter { ($0.grams ?? .zero) > .zero && !recorded.contains($0.tool) }
                if let first = missing.first {
                    throw InventoryError.invalid("Choose a spool for tool \(first.tool + 1) before completing this print.")
                }
            }
            let needingAnswer = try snapshot().spoolsNeedingCountAnswer(executionID: executionID)
            for use in consumption where use.grams > .zero {
                var spool = try storedSpool(use.spoolID)
                var isRemovedSinceRecording = false
                if spool.isVoided {
                    let earlier = try database.scalar(
                        "SELECT count(*) FROM ledger WHERE execution_id = ? AND spool_id = ?",
                        [.uuid(executionID), .uuid(use.spoolID)])
                    isRemovedSinceRecording = earlier.int != 0
                    if !isRemovedSinceRecording { spool = try liveSpool(use.spoolID) }
                }
                let needsAnswer = needingAnswer.contains(use.spoolID)
                if needsAnswer && use.coveredByWeighing == nil && !isRemovedSinceRecording {
                    throw InventoryError.invalid(
                        "\(spool.displayName) was weighed or set by hand. Say whether that already includes this print.")
                }
                if use.coveredByWeighing == true || isRemovedSinceRecording {
                    guard needsAnswer || isRemovedSinceRecording else {
                        throw InventoryError.invalid("\(spool.displayName) has no weighing that could include this print.")
                    }
                    // Added first, so the balance never dips; net effect on what is left is zero.
                    try post(
                        LedgerEntry(
                            spoolID: use.spoolID, kind: .correction, delta: use.grams, basis: .measured, date: date,
                            note: LedgerKind.coveredNote, executionID: executionID, tool: use.tool),
                        key: "covered:\(executionID):\(execution.revision):\(use.tool)")
                } else {
                    try requireAvailable(use.grams, in: spool)
                }
                try post(
                    LedgerEntry(
                        spoolID: use.spoolID, kind: outcome == .completed ? .printCompleted : .printFailed,
                        delta: -use.grams, basis: use.basis, date: date, note: job.name,
                        executionID: executionID, tool: use.tool),
                    key: "execution:\(executionID):\(execution.revision):\(use.tool)")
            }
            execution.assignments = consumption.map { ToolAssignment(tool: $0.tool, spoolID: $0.spoolID) }
                .sorted { $0.tool < $1.tool }
            execution.state = outcome
            execution.finishedAt = date
            execution.note = note
            try write(execution)
        }
    }

    /// Reverses a finished print's deductions and returns it to planned.
    public func reopen(_ executionID: UUID) throws {
        try database.transaction {
            var execution = try storedExecution(executionID)
            guard execution.state.isFinished, execution.deletedAt == nil else {
                throw InventoryError.invalid("Only finished prints can be reopened.")
            }
            let open = try database.query(
                """
                SELECT e.id FROM ledger e WHERE e.execution_id = ? AND e.reverses_id IS NULL
                AND NOT EXISTS (SELECT 1 FROM ledger r WHERE r.reverses_id = e.id)
                ORDER BY e.delta_mg
                """, [.uuid(executionID)])
            for row in open {
                guard let id = row[0].text.flatMap(UUID.init) else { continue }
                try reverse(entryID: id, note: "Print reopened", reopening: true)
            }
            execution.state = .planned
            execution.finishedAt = nil
            execution.revision += 1
            try write(execution)
        }
    }

    /// Deletes a job that never affected inventory.
    public func deleteJob(_ jobID: UUID) throws {
        try database.transaction {
            let used = try database.scalar(
                "SELECT count(*) FROM ledger WHERE execution_id IN (SELECT id FROM executions WHERE job_id = ?)",
                [.uuid(jobID)])
            guard used.int == 0 else {
                throw InventoryError.invalid(
                    "This job has inventory history, so it is kept. Reopen its prints to return the filament.")
            }
            guard try executions(of: jobID).allSatisfy({ $0.deletedAt == nil }) else {
                throw InventoryError.invalid("A deleted print of this job can still be restored, so the job is kept.")
            }
            try database.query("DELETE FROM executions WHERE job_id = ?", [.uuid(jobID)])
            try database.query("DELETE FROM jobs WHERE id = ?", [.uuid(jobID)])
        }
    }

    // MARK: - Internals

    func storedExecution(_ id: UUID) throws -> PrintExecution {
        try record(PrintExecution.self, from: "executions", id: id, named: "The print")
    }

    private func executions(of jobID: UUID) throws -> [PrintExecution] {
        try database.query("SELECT data FROM executions WHERE job_id = ?", [.uuid(jobID)])
            .map { try decode(PrintExecution.self, $0[0]) }
    }

    private func insert(_ execution: PrintExecution) throws {
        try database.query(
            "INSERT INTO executions(id, job_id, data) VALUES (?, ?, ?)",
            [.uuid(execution.id), .uuid(execution.jobID), try encode(execution)])
    }

    func write(_ execution: PrintExecution) throws {
        try database.query(
            "UPDATE executions SET data = ? WHERE id = ?", [try encode(execution), .uuid(execution.id)])
    }
}
