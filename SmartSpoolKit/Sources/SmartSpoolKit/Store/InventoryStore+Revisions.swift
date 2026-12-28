import Foundation

/// What a finished print's record should say.
public struct PrintRevision: Hashable, Sendable {
    public var name: String
    public var outcome: ExecutionState
    public var finishedAt: Date
    public var seconds: Int?
    public var note: String
    /// One per tool. `coveredByWeighing` carries the answer when the preview asks about that spool.
    public var uses: [Consumption]

    public init(
        name: String, outcome: ExecutionState, finishedAt: Date, seconds: Int? = nil, note: String = "",
        uses: [Consumption]
    ) {
        self.name = name
        self.outcome = outcome
        self.finishedAt = finishedAt
        self.seconds = seconds
        self.note = note
        self.uses = uses
    }
}

public enum PrintChange: Hashable, Sendable {
    case edit(PrintRevision)
    /// Returns the filament and hides the record. It can be restored.
    case delete
    case restore
}

public struct SpoolEffect: Hashable, Sendable, Identifiable {
    public var spoolID: UUID
    public var name: String
    public var before: Grams
    public var after: Grams
    public var id: UUID { spoolID }
}

/// What a change would do, worked out by doing it and undoing it.
public struct CorrectionPreview: Hashable, Sendable {
    /// Which print this describes, and as it was when previewed.
    public var executionID = UUID()
    public var basedOnRevision = 0
    /// Set when the print is already as the change would leave it.
    public var changesNothing = false
    /// Every spool the print touches before or after, in tool order.
    public var effects: [SpoolEffect] = []
    /// Spools for which the user must say whether their last count already includes this print.
    public var questions: [UUID] = []
    /// Things the user must read and accept before applying.
    public var cautions: [String] = []
}

extension LibrarySnapshot {
    public func name(of execution: PrintExecution) -> String {
        execution.nameOverride ?? job(execution.jobID)?.name ?? "Print"
    }

    public func seconds(of execution: PrintExecution) -> Int? {
        // An override of zero means the time was removed.
        let seconds = execution.secondsOverride ?? job(execution.jobID)?.metadata.estimatedSeconds
        return seconds == 0 ? nil : seconds
    }

    /// The finished print as it stands, ready to be changed.
    public func revision(of executionID: UUID) -> PrintRevision? {
        guard let execution = executions.first(where: { $0.id == executionID }), execution.state.isFinished
        else { return nil }
        let reversed = reversedEntryIDs
        let open = ledger.filter {
            $0.executionID == executionID && $0.reversesID == nil && !reversed.contains($0.id)
                && $0.kind.isConsumption
        }
        let uses = execution.assignments.map { assignment in
            let entry = open.first { $0.tool == assignment.tool }
            return Consumption(
                tool: assignment.tool, spoolID: entry?.spoolID ?? assignment.spoolID,
                grams: entry.map { -$0.delta } ?? .zero, basis: entry?.basis ?? .declared)
        }
        return PrintRevision(
            name: name(of: execution), outcome: execution.state,
            finishedAt: execution.finishedAt ?? execution.createdAt, seconds: seconds(of: execution),
            note: execution.note, uses: uses)
    }
}

extension InventoryStore {
    /// Runs the change and rolls it back, so what is shown is exactly what applying does.
    public func previewCorrection(_ change: PrintChange, of executionID: UUID) throws -> CorrectionPreview {
        struct Rollback: Error { let preview: CorrectionPreview }
        do {
            try database.transaction {
                if let preview = try perform(change, on: executionID) { throw Rollback(preview: preview) }
                var nothing = CorrectionPreview()
                nothing.executionID = executionID
                nothing.basedOnRevision = try storedExecution(executionID).revision
                nothing.changesNothing = true
                throw Rollback(preview: nothing)
            }
        } catch let rollback as Rollback {
            return rollback.preview
        }
        return CorrectionPreview()
    }

    /// Makes the change in one transaction. Nothing happens if it has already been made, and it is
    /// refused if its effect is no longer the one previewed.
    public func applyCorrection(_ change: PrintChange, of executionID: UUID, expecting preview: CorrectionPreview)
        throws
    {
        try database.transaction {
            guard let actual = try perform(change, on: executionID) else { return }
            guard actual.questions.isEmpty else {
                throw InventoryError.invalid("Say whether the last weighing already includes this print.")
            }
            guard actual == preview else {
                throw InventoryError.invalid(
                    "The print or the inventory changed after this was previewed. Check it again before saving.")
            }
        }
    }

    /// `nil` when the print is already as the change would leave it.
    private func perform(_ change: PrintChange, on executionID: UUID) throws -> CorrectionPreview? {
        var execution = try storedExecution(executionID)
        let job = try record(PrintJob.self, from: "jobs", id: execution.jobID, named: "The print job")
        switch change {
        case .delete where execution.deletedAt != nil: return nil
        case .restore where execution.deletedAt == nil: return nil
        case .edit where execution.deletedAt != nil:
            throw InventoryError.invalid("Restore this print before editing it.")
        default: break
        }
        guard execution.state.isFinished else {
            throw InventoryError.invalid("Only finished prints can be changed this way.")
        }

        let ledger = try database.query("SELECT data FROM ledger ORDER BY seq")
            .map { try decode(LedgerEntry.self, $0[0]) }
        let spools = try database.query("SELECT data FROM spools").map { try decode(Spool.self, $0[0]) }
        var snapshot = LibrarySnapshot()
        snapshot.spools = spools
        snapshot.ledger = ledger
        let history = PrintHistory(snapshot: snapshot, executionID: executionID)

        let oldDate = execution.finishedAt ?? execution.createdAt
        let oldName = execution.nameOverride ?? job.name
        let oldUses: [Consumption] = execution.assignments.map { assignment in
            let entry = history.open(tool: assignment.tool)
            return Consumption(
                tool: assignment.tool, spoolID: entry?.spoolID ?? assignment.spoolID,
                grams: entry.map { -$0.delta } ?? .zero, basis: entry?.basis ?? .declared)
        }

        var target: PrintRevision
        switch change {
        case .edit(var revision):
            revision.name = revision.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !revision.name.isEmpty else { throw InventoryError.invalid("Give the print a name.") }
            guard revision.outcome.isFinished else {
                throw InventoryError.invalid("Choose completed, failed or canceled.")
            }
            guard Set(revision.uses.map(\.tool)).count == revision.uses.count else {
                throw InventoryError.invalid("Each tool can be recorded only once.")
            }
            guard revision.uses.allSatisfy({ $0.grams >= .zero }) else {
                throw InventoryError.invalid("Filament used cannot be negative.")
            }
            guard Set(revision.uses.map(\.tool)).isSuperset(of: oldUses.map(\.tool)) else {
                throw InventoryError.invalid("Enter an amount for every tool, using 0 if it used nothing.")
            }
            if revision.outcome == .completed {
                let needed = job.metadata.tools.filter { ($0.grams ?? .zero) > .zero }.map(\.tool)
                if let missing = needed.first(where: { tool in !revision.uses.contains { $0.tool == tool } }) {
                    throw InventoryError.invalid("Choose a spool for tool \(missing + 1) before marking this print completed.")
                }
            }
            let unchanged =
                revision.name == oldName && revision.outcome == execution.state && revision.finishedAt == oldDate
                && (revision.seconds ?? 0) == (execution.secondsOverride ?? job.metadata.estimatedSeconds ?? 0)
                && revision.note == execution.note
                && Self.amounts(revision.uses) == Self.amounts(oldUses)
            if unchanged { return nil }
            target = revision
        case .delete:
            target = PrintRevision(
                name: oldName, outcome: execution.state, finishedAt: oldDate, note: execution.note, uses: [])
        case .restore:
            target = PrintRevision(
                name: oldName, outcome: execution.state, finishedAt: oldDate, note: execution.note,
                uses: (execution.removedUses ?? []).map {
                    Consumption(tool: $0.tool, spoolID: $0.spoolID, grams: $0.grams, basis: $0.basis)
                })
        }

        var preview = CorrectionPreview()
        preview.executionID = executionID
        preview.basedOnRevision = execution.revision
        var touched: [UUID] = []
        for id in oldUses.map(\.spoolID) + target.uses.map(\.spoolID) where !touched.contains(id) {
            touched.append(id)
        }
        var before: [UUID: Grams] = [:]
        for id in touched { before[id] = try balance(id) }

        // Tools whose ledger entries must be rewritten.
        let restamp = target.finishedAt != oldDate || target.outcome != execution.state
        var rewrite: [(tool: Int, old: Consumption?, new: Consumption?)] = []
        for tool in Set(oldUses.map(\.tool) + target.uses.map(\.tool)).sorted() {
            let old = history.open(tool: tool) == nil ? nil : oldUses.first { $0.tool == tool }
            let new = target.uses.first { $0.tool == tool && $0.grams > .zero }
            if old == nil && new == nil { continue }
            if !restamp, let old, let new, old.spoolID == new.spoolID, old.grams == new.grams, old.basis == new.basis {
                continue
            }
            rewrite.append((tool, old, new))
        }

        // What deleting takes away, so restoring knows what to take again and why it may not.
        var removed: [RemovedUse] = []
        if change == .delete {
            for item in rewrite {
                guard let old = item.old else { continue }
                let isCovered = history.isCovered(tool: item.tool, spool: old.spoolID)
                removed.append(
                    RemovedUse(
                        tool: item.tool, spoolID: old.spoolID, grams: old.grams, basis: old.basis, covered: isCovered,
                        countID: isCovered ? history.count(of: old.spoolID)?.id : nil))
            }
        }

        // Decide what the new deductions do to their spools before anything is rewritten. A count either
        // includes this print or it does not, so tools sharing a spool get one answer.
        var covered: [Int: Bool] = [:]
        for spoolID in touched {
            let items = rewrite.filter { $0.new?.spoolID == spoolID }
            guard !items.isEmpty else { continue }
            let spool = try storedSpool(spoolID)
            // A tool already deducting from this spool, whether or not it is being rewritten.
            let established = oldUses.first { $0.spoolID == spoolID && history.open(tool: $0.tool) != nil }
            let answers = Set(target.uses.filter { $0.spoolID == spoolID }.compactMap(\.coveredByWeighing))
            guard answers.count <= 1 else {
                throw InventoryError.invalid(
                    "Give one answer for \(spool.displayName): its last weighing either includes this print or not.")
            }
            let count = history.count(of: spoolID)
            func asked() -> Bool {
                if let answer = answers.first { return answer }
                preview.questions.append(spoolID)
                return true
            }

            if change == .restore {
                for item in items {
                    let saved = execution.removedUses?.first { $0.tool == item.tool }
                    let stillSupported = saved?.covered == true && (saved?.countID.map(history.stands) ?? true)
                    covered[item.tool] =
                        spool.isVoided || stillSupported
                        || history.countedSinceRemoval(tool: item.tool, spool: spoolID)
                    if saved?.covered == true && covered[item.tool] == false {
                        preview.cautions.append(
                            "The weighing that allowed for this print on \(spool.displayName) has been undone, "
                                + "so restoring takes its filament again.")
                    }
                }
                continue
            }

            let decision: Bool
            if spool.isVoided {
                if established == nil { _ = try liveSpool(spoolID) }
                decision = true
            } else if let established {
                let wasCovered = history.isCovered(tool: established.tool, spool: spoolID)
                // A finish date moved across a count changes what that count can have included.
                if let count, (target.finishedAt <= count.date) != (oldDate <= count.date),
                    wasCovered != (target.finishedAt <= count.date)
                {
                    decision = asked()
                } else {
                    decision = wasCovered
                }
            } else if let count {
                if count.date >= target.finishedAt {
                    decision = true
                } else if let slicedAt = job.metadata.slicedAt, count.date < slicedAt {
                    decision = false
                } else {
                    decision = asked()
                }
            } else {
                decision = false
            }
            for item in items { covered[item.tool] = decision }
        }

        execution.revision += 1
        // Deductions are undone before "already included" corrections, so the balance never dips.
        let undone = rewrite.compactMap { $0.old == nil ? nil : $0.tool }
        for entry in history.openEntries.filter({ $0.tool.map(undone.contains) == true }).sorted(by: { $0.delta < $1.delta }) {
            try reverse(entryID: entry.id, note: change == .delete ? "Print deleted" : "Print corrected", reopening: true)
        }
        for item in rewrite {
            guard let new = item.new else { continue }
            let isCovered = covered[item.tool] ?? false
            if isCovered {
                try post(
                    LedgerEntry(
                        spoolID: new.spoolID, kind: .correction, delta: new.grams, basis: .measured,
                        date: target.finishedAt, note: LedgerKind.coveredNote, executionID: executionID,
                        tool: item.tool),
                    key: "covered:\(executionID):\(execution.revision):\(item.tool)")
            } else {
                try requireAvailable(new.grams, in: try storedSpool(new.spoolID))
            }
            try post(
                LedgerEntry(
                    spoolID: new.spoolID, kind: target.outcome == .completed ? .printCompleted : .printFailed,
                    delta: -new.grams, basis: new.basis, date: target.finishedAt, note: target.name,
                    executionID: executionID, tool: item.tool),
                key: "execution:\(executionID):\(execution.revision):\(item.tool)")
        }

        for id in touched {
            let spool = try storedSpool(id)
            let effect = SpoolEffect(spoolID: id, name: spool.displayName, before: before[id]!, after: try balance(id))
            preview.effects.append(effect)
            let amountsChanged = rewrite.contains {
                ($0.old?.spoolID == id || $0.new?.spoolID == id)
                    && ($0.old?.grams != $0.new?.grams || $0.old?.spoolID != $0.new?.spoolID)
            }
            // A date change alone can move a balance, so the hand-adjustment warning follows the balance.
            if effect.before == effect.after {
                if amountsChanged, let count = history.count(of: id), !spool.isVoided {
                    preview.cautions.append(
                        "\(effect.name) stays at \(effect.after.formatted). \(history.describe(count)) "
                            + "That already allows for this print, so only the print's record changes.")
                }
            } else if let adjusted = history.handAdjustment(spool: id) {
                preview.cautions.append(
                    "You changed \(effect.name) by hand after this print (\(adjusted.delta > .zero ? "+" : "")"
                        + "\(adjusted.delta.formatted)). If that was already making up for this print, "
                        + "changing it here counts it twice.")
            }
        }

        execution.state = target.outcome
        execution.finishedAt = target.finishedAt
        execution.note = target.note
        switch change {
        case .edit:
            execution.nameOverride = target.name == job.name ? nil : target.name
            let seconds = target.seconds ?? 0
            execution.secondsOverride = seconds == (job.metadata.estimatedSeconds ?? 0) ? nil : seconds
            execution.assignments = target.uses.map { ToolAssignment(tool: $0.tool, spoolID: $0.spoolID) }
                .sorted { $0.tool < $1.tool }
        case .delete:
            execution.deletedAt = Date()
            execution.removedUses = removed
        case .restore:
            execution.deletedAt = nil
            execution.removedUses = nil
        }
        try write(execution)
        return preview
    }

    private static func amounts(_ uses: [Consumption]) -> [String] {
        // Nothing used has no basis to differ in.
        uses.map { "\($0.tool) \($0.spoolID) \($0.grams.milligrams) \($0.grams > .zero ? $0.basis.rawValue : "")" }
            .sorted()
    }
}

/// How one print sits in the ledger: what it deducted, and which counts came after it.
private struct PrintHistory {
    let snapshot: LibrarySnapshot
    let executionID: UUID
    private let reversed: Set<UUID>

    init(snapshot: LibrarySnapshot, executionID: UUID) {
        self.snapshot = snapshot
        self.executionID = executionID
        reversed = snapshot.reversedEntryIDs
    }

    /// Entries of this print that still stand.
    var openEntries: [LedgerEntry] {
        snapshot.ledger.filter { $0.executionID == executionID && $0.reversesID == nil && !reversed.contains($0.id) }
    }

    func open(tool: Int) -> LedgerEntry? { openEntries.first { $0.tool == tool && $0.kind.isConsumption } }

    /// The latest weighing, set amount or part-used addition that still stands.
    func count(of spool: UUID) -> LedgerEntry? { snapshot.latestCount(spool)?.entry }

    /// Whether a count recorded earlier has not been undone.
    func stands(_ count: UUID) -> Bool { !reversed.contains(count) }

    private func countedAfter(_ index: Int, spool: UUID) -> Bool {
        snapshot.ledger.dropFirst(index + 1).contains {
            $0.spoolID == spool && $0.kind.isCount && !reversed.contains($0.id)
        }
    }

    /// Whether the print's deduction is cancelled out, or outranked by a later count.
    func isCovered(tool: Int, spool: UUID) -> Bool {
        if openEntries.contains(where: {
            $0.tool == tool && $0.spoolID == spool && $0.kind == .correction && $0.note == LedgerKind.coveredNote
        }) {
            return true
        }
        guard let entry = open(tool: tool), let index = snapshot.ledger.firstIndex(where: { $0.id == entry.id })
        else { return false }
        return countedAfter(index, spool: spool)
    }

    /// Whether the spool was counted after the print's deduction there was taken back.
    func countedSinceRemoval(tool: Int, spool: UUID) -> Bool {
        guard let index = snapshot.ledger.lastIndex(where: {
            $0.executionID == executionID && $0.tool == tool && $0.spoolID == spool && $0.reversesID != nil
        }) else { return false }
        return countedAfter(index, spool: spool)
    }

    /// The latest hand adjustment made after this print was recorded on the spool.
    func handAdjustment(spool: UUID) -> LedgerEntry? {
        guard let first = snapshot.ledger.firstIndex(where: { $0.executionID == executionID }) else { return nil }
        return snapshot.ledger.dropFirst(first + 1).last {
            $0.spoolID == spool && $0.kind == .manualAdjustment && !reversed.contains($0.id)
        }
    }

    func describe(_ count: LedgerEntry) -> String {
        let when = count.date.formatted(date: .abbreviated, time: .shortened)
        return switch count.kind {
        case .weighing: "You weighed it on \(when)."
        case .stockCount: "You set its remaining weight on \(when)."
        default: "You added it already part-used on \(when)."
        }
    }
}
