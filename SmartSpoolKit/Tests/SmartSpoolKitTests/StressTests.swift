import Foundation
import Testing
@testable import SmartSpoolKit

/// Seeded, so a failure can be replayed.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A second implementation of the accounting rules, written from the product's point of view:
/// each spool has a weight that is physically on it, and a later scale reading beats older history.
/// It knows nothing about correction entries, idempotency keys or transactions.
private struct Model {
    struct Change {
        var spool: UUID
        var milligrams: Int64
        var sequence: Int
        var isWeighing = false
        var isConsumption = false
        var undone = false
        /// Something older was corrected after this count, so the count can no longer be taken back.
        var locked = false
        var isOffset = false
        /// A print that actually took filament, which answers any earlier count.
        var tookFilament = false
        var order = 0
    }
    struct Print {
        var id: UUID
        var jobID: UUID
        var toolGrams: [Int64]
        var state = ExecutionState.imported
        var changes: [Int] = []
        var addedAt = 0
    }

    var weight: [UUID: Int64] = [:]
    var emptyWeight: [UUID: Int64] = [:]
    var removed: Set<UUID> = []
    var changes: [Change] = []
    /// Ledger ids of entries made outside prints, which a user can undo one at a time.
    var byHand: [(entry: UUID, change: Int)] = []
    var prints: [Print] = []
    var spools: [UUID] = []

    @discardableResult
    mutating func record(
        _ spool: UUID, _ delta: Int64, weighing: Bool = false, consumption: Bool = false, offset: Bool = false
    ) -> Int {
        weight[spool, default: 0] += delta
        changes.append(
            Change(
                spool: spool, milligrams: delta, sequence: changes.count, isWeighing: weighing,
                isConsumption: consumption))
        changes[changes.count - 1].isOffset = offset
        return changes.count - 1
    }

    /// False when the undo is not allowed, in which case nothing changes.
    mutating func undo(_ index: Int) -> Bool {
        let change = changes[index]
        guard !change.undone else { return false }
        if change.isWeighing {
            // A count can be taken back only while nothing recorded since still stands on it.
            let dependent = changes.contains { $0.spool == change.spool && !$0.undone && $0.sequence > change.sequence }
            guard !dependent, !change.locked else { return false }
        }
        let later = changes.indices.filter {
            changes[$0].spool == change.spool && changes[$0].isWeighing && !changes[$0].undone
                && changes[$0].sequence > change.sequence
        }
        for count in later { changes[count].locked = true }
        // Removal is a final count of zero.
        if later.isEmpty && !removed.contains(change.spool) {
            guard weight[change.spool]! - change.milligrams >= 0 else { return false }
            weight[change.spool]! -= change.milligrams
        }
        changes[index].undone = true
        return true
    }

    /// Would a person need to say whether a count already includes this print?
    func needsCountAnswer(_ spool: UUID, for print: Print) -> Bool {
        // Offsets and removals are bookkeeping, not events a person would call "the last thing".
        let events = changes.filter { $0.spool == spool && !$0.undone && !$0.isOffset }
        if events.last(where: { $0.isWeighing || $0.tookFilament })?.isWeighing == true { return true }
        return events.contains { event in
            event.isWeighing
                && (event.sequence >= print.addedAt
                    || print.changes.contains { changes[$0].spool == spool && changes[$0].sequence < event.sequence })
        }
    }

    func used(by print: Print) -> Int64 {
        print.changes.reduce(0) {
            $0 + (changes[$1].isConsumption && !changes[$1].undone ? -changes[$1].milligrams : 0)
        }
    }
}

private struct Outcome {
    var name: String
    var succeeded: Bool
}

/// Tenths of a gram, expressed in milligrams.
private func amount(upTo grams: Int, _ random: inout SplitMix64) -> Int64 {
    Int64.random(in: 0...Int64(grams) * 10, using: &random) * 100
}

/// Runs a store call and requires that the store and the model agree on whether it is allowed.
private func attempt(_ name: String, expected: Bool, _ body: () async throws -> Void) async throws -> Outcome {
    do {
        try await body()
    } catch let error as InventoryError {
        try #require(!expected, "\(name) was refused: \(error.localizedDescription)")
        return Outcome(name: name, succeeded: false)
    }
    try #require(expected, "\(name) succeeded but the model says it must be refused")
    return Outcome(name: name, succeeded: true)
}

private let noop = Outcome(name: "noop", succeeded: true)

@Suite struct StressTests {
    /// 40 seeds × 250 operations. Any disagreement between the store and the model fails with the seed.
    @Test(arguments: 0..<40)
    func randomOperationsMatchTheReferenceModel(seed: Int) async throws {
        var random = SplitMix64(state: UInt64(seed) &+ 1)
        let store = try InventoryStore(url: nil)
        var model = Model()
        var history: [String] = []

        for step in 0..<250 {
            let before = try await store.snapshot()
            let outcome = try await apply(store, &model, &random)
            history.append("\(step): \(outcome.name)\(outcome.succeeded ? "" : " (refused)")")
            let after = try await store.snapshot()
            let context: Comment = "seed \(seed): \(history.suffix(12).joined(separator: "; "))"

            if !outcome.succeeded {
                // A refused operation leaves nothing behind.
                try #require(after.ledger == before.ledger, context)
                try #require(after.executions == before.executions, context)
                try #require(after.spools == before.spools, context)
                try #require(after.jobs == before.jobs, context)
            }
            // The ledger is append-only.
            try #require(Array(after.ledger.prefix(before.ledger.count)) == before.ledger, context)

            for spool in model.spools {
                let balance = after.remaining(spool).milligrams
                try #require(balance == model.weight[spool]!, context)
                try #require(balance >= 0, context)
                let summed = after.ledger.filter { $0.spoolID == spool }.reduce(Int64(0)) { $0 + $1.delta.milligrams }
                try #require(summed == balance, context)
            }
            for print in model.prints {
                let execution = try #require(after.executions.first { $0.id == print.id }, context)
                try #require(execution.state == print.state, context)
                try #require(after.used(byExecution: print.id).milligrams == model.used(by: print), context)
            }
        }
    }

    private func apply(
        _ store: InventoryStore, _ model: inout Model, _ random: inout SplitMix64
    ) async throws -> Outcome {
        let choice = Int.random(in: 0..<100, using: &random)
        if model.spools.count < 3 || choice < 6 {
            let remaining = amount(upTo: 1200, &random)
            var spool = pla()
            spool.emptySpoolWeight = Grams(200)
            let added = try await store.addSpool(NewSpool(spool, remaining: Grams(milligrams: remaining)))
            model.spools.append(added.id)
            model.emptyWeight[added.id] = 200_000
            model.record(added.id, remaining)
            return Outcome(name: "add", succeeded: true)
        }
        let spool = model.spools.randomElement(using: &random)!
        let live = !model.removed.contains(spool)

        switch choice {
        case 6..<16:
            let kind: LedgerKind = [.waste, .maintenance, .manualAdjustment].randomElement(using: &random)!
            var delta = -amount(upTo: 300, &random) - 100
            if kind == .manualAdjustment && Bool.random(using: &random) { delta = -delta }
            let result = try await attempt("adjust \(kind)", expected: live && model.weight[spool]! + delta >= 0) {
                try await store.adjust(spoolID: spool, kind: kind, delta: Grams(milligrams: delta))
            }
            if result.succeeded {
                let index = model.record(spool, delta, consumption: kind.isConsumption)
                model.byHand.append((try await store.snapshot().ledger.last!.id, index))
            }
            return result

        case 16..<24:
            let gross = amount(upTo: 1300, &random)
            let net = gross - (model.emptyWeight[spool] ?? 0)
            let legal = live && model.emptyWeight[spool] != nil && net >= 0
            let result = try await attempt("weigh", expected: legal) {
                try await store.weigh(spoolID: spool, gross: Grams(milligrams: gross))
            }
            if result.succeeded {
                let index = model.record(spool, net - model.weight[spool]!, weighing: true)
                model.byHand.append((try await store.snapshot().ledger.last!.id, index))
            }
            return result

        case 24..<28:
            let target = amount(upTo: 1000, &random)
            let result = try await attempt("set remaining", expected: live) {
                try await store.setRemaining(spoolID: spool, to: Grams(milligrams: target))
            }
            if result.succeeded {
                let index = model.record(spool, target - model.weight[spool]!, weighing: true)
                model.byHand.append((try await store.snapshot().ledger.last!.id, index))
            }
            return result

        case 28..<34:
            let open = model.byHand.filter { !model.changes[$0.change].undone }
            guard let chosen = open.randomElement(using: &random) else { return noop }
            var trial = model
            let legal = trial.undo(chosen.change)
            let result = try await attempt("undo entry", expected: legal) {
                try await store.reverse(entryID: chosen.entry)
            }
            if result.succeeded { model = trial }
            return result

        case 34..<46:
            let toolGrams = (0..<Int.random(in: 1...3, using: &random)).map { _ in amount(upTo: 200, &random) + 100 }
            var job = PrintJob(
                name: "part",
                metadata: SliceMetadata(
                    tools: toolGrams.enumerated().map {
                        ToolUsage(tool: $0.offset, grams: Grams(milligrams: $0.element))
                    }))
            job.fileHash = UUID().uuidString
            let execution = try #require(try await store.addJob(job).execution)
            model.prints.append(
                Model.Print(id: execution.id, jobID: job.id, toolGrams: toolGrams, addedAt: model.changes.count))
            // Importing the same file again never creates a second print.
            #expect(try await store.addJob(job).isDuplicate)
            return Outcome(name: "import job", succeeded: true)

        case 46..<72:
            guard let index = model.prints.indices.randomElement(using: &random) else { return noop }
            let print = model.prints[index]
            let state: ExecutionState = [.completed, .completed, .failed, .canceled].randomElement(using: &random)!
            let consumption = print.toolGrams.indices.map { tool in
                // Often the same spool for two tools, sometimes a removed one.
                let chosen = Bool.random(using: &random) ? spool : model.spools.randomElement(using: &random)!
                return Consumption(
                    tool: tool, spoolID: chosen, grams: Grams(milligrams: print.toolGrams[tool]), basis: .estimated,
                    coveredByWeighing: [nil, false, false, false, true].randomElement(using: &random)!)
            }
            var trial = model
            var legal = true
            if print.state.isFinished {
                legal = print.state == state  // repeating is a no-op, switching outcome is refused
            } else {
                // Decided from what was true before this print was recorded.
                let asked = Set(consumption.map(\.spoolID).filter { model.needsCountAnswer($0, for: print) })
                for use in consumption {
                    let grams = use.grams.milligrams
                    let covered = use.coveredByWeighing == true
                    // Recording again on a spool removed meanwhile keeps the use and takes nothing.
                    if trial.removed.contains(use.spoolID)
                        && print.changes.contains(where: { model.changes[$0].spool == use.spoolID })
                    {
                        trial.prints[index].changes.append(trial.record(use.spoolID, grams, offset: true))
                        trial.prints[index].changes.append(trial.record(use.spoolID, -grams, consumption: true))
                        continue
                    }
                    if trial.removed.contains(use.spoolID)
                        || (asked.contains(use.spoolID) && use.coveredByWeighing == nil)
                        || (covered && !asked.contains(use.spoolID))
                        || (!covered && trial.weight[use.spoolID]! < grams)
                    {
                        legal = false
                        break
                    }
                    if covered {
                        trial.prints[index].changes.append(trial.record(use.spoolID, grams, offset: true))
                    }
                    trial.prints[index].changes.append(trial.record(use.spoolID, -grams, consumption: true))
                    trial.changes[trial.changes.count - 1].tookFilament = !covered
                }
                trial.prints[index].state = state
            }
            let result = try await attempt("finish \(state) from \(print.state)", expected: legal) {
                try await store.finish(print.id, as: state, consumption: consumption)
            }
            if result.succeeded {
                if !print.state.isFinished { model = trial }
                // A duplicate notification or double click changes nothing.
                let ledger = try await store.snapshot().ledger
                try await store.finish(print.id, as: state, consumption: consumption)
                #expect(try await store.snapshot().ledger == ledger)
            }
            return result

        case 72..<82:
            let finished = model.prints.indices.filter { model.prints[$0].state.isFinished }
            guard let index = finished.randomElement(using: &random) else { return noop }
            var trial = model
            // Consumption is returned first, then any "already weighed" offsets.
            let open = trial.prints[index].changes.filter { !trial.changes[$0].undone }
                .sorted { trial.changes[$0].milligrams < trial.changes[$1].milligrams }
            let legal = open.allSatisfy { trial.undo($0) }
            trial.prints[index].state = .planned
            let id = model.prints[index].id
            let result = try await attempt("reopen", expected: legal) { try await store.reopen(id) }
            if result.succeeded { model = trial }
            return result

        case 82..<86:
            guard let source = model.prints.randomElement(using: &random) else { return noop }
            let execution = try await store.printAgain(jobID: source.jobID)
            model.prints.append(
                Model.Print(
                    id: execution.id, jobID: source.jobID, toolGrams: source.toolGrams, state: .planned,
                    addedAt: model.changes.count))
            return Outcome(name: "print again", succeeded: true)

        case 86..<89:
            try await store.voidSpool(spool)
            if live {
                model.record(spool, -model.weight[spool]!)
                model.removed.insert(spool)
            }
            return Outcome(name: "remove spool", succeeded: true)

        case 89..<92:
            let weights = (0..<Int.random(in: 1...4, using: &random)).map { _ in amount(upTo: 1000, &random) }
            let batch = try await store.importSpools(
                weights.map { weight in
                    var blank = pla()
                    blank.emptySpoolWeight = nil
                    return NewSpool(blank, remaining: Grams(milligrams: weight))
                }, fileName: "sheet.csv")
            let snapshot = try await store.snapshot()
            let imported = snapshot.spools.filter { $0.importBatchID == batch.id }.map(\.id)
            try #require(imported.count == weights.count)
            for id in imported {
                model.spools.append(id)
                model.record(id, snapshot.remaining(id).milligrams)
            }
            #expect(imported.map { model.weight[$0]! }.sorted() == weights.sorted())
            guard Bool.random(using: &random) else { return Outcome(name: "import", succeeded: true) }
            #expect(try await store.rollbackImport(batch.id).isEmpty)
            for id in imported {
                model.record(id, -model.weight[id]!)
                model.removed.insert(id)
            }
            return Outcome(name: "import and roll back", succeeded: true)

        default:
            // One invalid spool anywhere in a batch means none of it is imported.
            var bad = pla()
            bad.material = " "
            return try await attempt("bad import", expected: false) {
                try await store.importSpools([NewSpool(pla()), NewSpool(pla()), NewSpool(bad)], fileName: "bad.csv")
            }
        }
    }
}
