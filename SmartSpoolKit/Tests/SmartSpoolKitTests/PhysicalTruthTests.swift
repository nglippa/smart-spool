import Foundation
import Testing
@testable import SmartSpoolKit

/// Judges the accounting by what is physically on the spool, not by the app's own rules.
///
/// A simulated person owns spools that lose filament when a print runs, weighs or sets them now and then,
/// records prints whenever they get round to it, and answers every question truthfully. Once everything
/// has been recorded, the app must agree with the spool.
private struct World {
    struct Spool {
        var id: UUID
        var grams: Int
        var addedWith: Int
        /// When each still-standing count was made, in steps.
        var counts: [Int] = []
    }

    struct Print {
        var spool: Int
        var grams: Int
        var sliced: Date?
        var ran: Int?
        var execution: UUID?
        var recorded = false
    }

    let store: InventoryStore
    var spools: [Spool] = []
    var prints: [Print] = []
    var step = 0
    /// Adjustments typed in by mistake, not yet undone.
    var mistakes: [UUID] = []
    var log: [String] = []

    mutating func addSpool(grams: Int) async throws {
        let id = try await store.addSpool(NewSpool(pla(), remaining: Grams(Double(grams)))).id
        // A part-used weight entered by hand is a count of what is there.
        spools.append(Spool(id: id, grams: grams, addedWith: grams, counts: grams == 1000 ? [] : [step]))
        log.append("add spool with \(grams) g")
    }

    /// `timed` is false for a print entered by hand, or a file that does not say when it was sliced.
    mutating func newPrint(spool: Int, grams: Int, timed: Bool) {
        prints.append(Print(spool: spool, grams: grams, sliced: timed ? Date() : nil))
        log.append("print \(prints.count - 1) sliced (\(grams) g, spool \(spool), time \(timed ? "known" : "unknown"))")
    }

    mutating func run(_ index: Int) {
        let print = prints[index]
        guard print.ran == nil, spools[print.spool].grams >= print.grams else { return }
        spools[print.spool].grams -= print.grams
        prints[index].ran = step
        log.append("print \(index) runs")
    }

    private func job(_ index: Int) -> PrintJob {
        var item = PrintJob(
            name: "print \(index)",
            metadata: SliceMetadata(tools: [ToolUsage(tool: 0, grams: Grams(Double(prints[index].grams)))]))
        item.fileHash = "print-\(index)"
        item.metadata.slicedAt = prints[index].sliced
        return item
    }

    /// Adding the file, which may happen before or long after it ran.
    mutating func importFile(_ index: Int) async throws {
        guard prints[index].execution == nil, !prints[index].recorded, prints[index].sliced != nil else { return }
        prints[index].execution = try await store.addJob(job(index)).execution?.id
        log.append("print \(index) file imported")
    }

    /// "Add as Planned": a print typed in by hand to be finished later, before or after it really ran.
    mutating func planByHand(_ index: Int) async throws {
        guard prints[index].execution == nil, !prints[index].recorded, prints[index].sliced == nil else { return }
        var item = job(index)
        item.id = UUID()
        try await store.recordPrint(
            item, spoolID: spools[prints[index].spool].id, grams: Grams(Double(prints[index].grams)), completed: false)
        prints[index].execution = try await store.snapshot().executions.first { $0.jobID == item.id }?.id
        log.append("print \(index) added as planned, by hand")
    }

    /// The person fixes the roll size of a spool that was added with the default.
    mutating func correctRollSize(_ spool: Int) async throws {
        let id = spools[spool].id
        guard var stored = try await store.snapshot().spool(id), spools[spool].addedWith != 1000 else { return }
        stored.originalNetWeight = Grams(Double(spools[spool].addedWith))
        try await store.updateSpool(stored)
        log.append("roll size of spool \(spool) corrected to \(spools[spool].addedWith) g")
    }

    /// The truthful answer: does a standing count already include this print?
    private func included(_ index: Int) -> Bool {
        let print = prints[index]
        return spools[print.spool].counts.contains { $0 > print.ran! }
    }

    mutating func record(_ index: Int) async throws {
        let print = prints[index]
        guard let _ = print.ran, !print.recorded else { return }
        let spool = spools[print.spool].id
        let asked = try await store.snapshot().spoolsNeedingCountAnswer(executionID: print.execution).contains(spool)
        let truth = included(index)
        if truth && !asked {
            throw Disagreement(reason: "print \(index) is already in a count, but no question was asked", log: log)
        }
        let answer: Bool? = asked ? truth : nil
        do {
            if let execution = print.execution {
                try await store.finish(
                    execution, as: .completed,
                    consumption: [
                        Consumption(
                            tool: 0, spoolID: spool, grams: Grams(Double(print.grams)), basis: .estimated,
                            coveredByWeighing: answer)
                    ])
            } else {
                var item = job(index)
                item.id = UUID()
                item.metadata.slicedAt = nil
                try await store.recordPrint(
                    item, spoolID: spool, grams: Grams(Double(print.grams)), completed: true,
                    coveredByWeighing: answer)
                prints[index].execution = try await store.snapshot().executions.first { $0.jobID == item.id }?.id
            }
        } catch {
            throw Disagreement(
                reason: "a truthful record of print \(index) was refused: \(error.localizedDescription)", log: log)
        }
        prints[index].recorded = true
        log.append("print \(index) recorded, answer \(answer.map(String.init) ?? "not asked")")
    }

    mutating func reopen(_ index: Int) async throws {
        guard prints[index].recorded, let execution = prints[index].execution else { return }
        try await store.reopen(execution)
        prints[index].recorded = false
        log.append("print \(index) reopened")
    }

    mutating func count(_ spool: Int, byScale: Bool) async throws {
        let id = spools[spool].id
        if byScale {
            try await store.weigh(spoolID: id, gross: Grams(Double(spools[spool].grams + 200)))
        } else {
            try await store.setRemaining(spoolID: id, to: Grams(Double(spools[spool].grams)))
        }
        spools[spool].counts.append(step)
        log.append("\(byScale ? "weigh" : "set") spool \(spool): \(spools[spool].grams) g")
    }

    mutating func waste(_ spool: Int, grams: Int) async throws {
        guard spools[spool].grams >= grams else { return }
        do {
            try await store.adjust(spoolID: spools[spool].id, kind: .waste, delta: Grams(Double(-grams)))
        } catch {
            throw Disagreement(reason: "real waste was refused: \(error.localizedDescription)", log: log)
        }
        spools[spool].grams -= grams
        log.append("waste \(grams) g from spool \(spool)")
    }

    /// Waste or added filament that never happened.
    mutating func mistake(_ spool: Int, grams: Int) async throws {
        let id = spools[spool].id
        guard try await store.balance(id) >= Grams(Double(-grams)) else { return }
        try await store.adjust(spoolID: id, kind: grams < 0 ? .waste : .manualAdjustment, delta: Grams(Double(grams)))
        mistakes.append(try await store.snapshot().ledger.last!.id)
        log.append("mistaken entry of \(grams) g on spool \(spool)")
    }

    mutating func undoMistake() async throws {
        guard let entry = mistakes.popLast() else { return }
        do {
            try await store.reverse(entryID: entry)
        } catch {
            throw Disagreement(reason: "a mistake could not be undone: \(error.localizedDescription)", log: log)
        }
        log.append("a mistaken entry is undone")
    }

    /// Records everything that ran, then compares with the physical spools.
    mutating func settle() async throws {
        while !mistakes.isEmpty { try await undoMistake() }
        for index in prints.indices where prints[index].ran != nil && !prints[index].recorded {
            step += 1
            try await record(index)
        }
        for (number, spool) in spools.enumerated() {
            let shown = try await store.balance(spool.id)
            guard shown == Grams(Double(spool.grams)) else {
                throw Disagreement(
                    reason: "spool \(number) holds \(spool.grams) g but the app says \(shown.formatted)", log: log)
            }
        }
    }
}

private struct Disagreement: Error {
    var reason: String
    var log: [String]
}

@Suite struct PhysicalTruthTests {
    @Test func theAppAgreesWithThePhysicalSpoolUnderAnyOrderOfEvents() async throws {
        var shortest: Disagreement?
        var failures = 0
        // Set SMARTSPOOL_HISTORIES for a longer search.
        let histories = ProcessInfo.processInfo.environment["SMARTSPOOL_HISTORIES"].flatMap(Int.init) ?? 3000
        for seed in 0..<histories {
            var random = SplitMix64(state: UInt64(seed) &+ 1)
            var world = World(store: try makeStore())
            do {
                try await world.addSpool(grams: Bool.random(using: &random) ? 1000 : 700)
                if Int.random(in: 0..<3, using: &random) == 0 { try await world.addSpool(grams: 1000) }
                for _ in 0..<Int.random(in: 3...14, using: &random) {
                    world.step += 1
                    let spool = Int.random(in: 0..<world.spools.count, using: &random)
                    let any = world.prints.isEmpty ? nil : Int.random(in: 0..<world.prints.count, using: &random)
                    switch Int.random(in: 0..<14, using: &random) {
                    case 0, 1:
                        world.newPrint(
                            spool: spool, grams: Int.random(in: 1...60, using: &random),
                            timed: Int.random(in: 0..<3, using: &random) > 0)
                    case 2: if let any { try await world.importFile(any) }
                    case 3, 4: if let any { world.run(any) }
                    case 5: if let any { try await world.record(any) }
                    case 6: try await world.count(spool, byScale: true)
                    case 7: try await world.count(spool, byScale: false)
                    case 8: try await world.waste(spool, grams: Int.random(in: 1...20, using: &random))
                    case 9:
                        try await world.mistake(
                            spool, grams: (Bool.random(using: &random) ? 1 : -1) * Int.random(in: 1...30, using: &random))
                    case 10: try await world.undoMistake()
                    case 11: if let any { try await world.planByHand(any) }
                    case 12: try await world.correctRollSize(spool)
                    default: if let any { try await world.reopen(any) }
                    }
                }
                try await world.settle()
            } catch let disagreement as Disagreement {
                failures += 1
                if disagreement.log.count < (shortest?.log.count ?? .max) { shortest = disagreement }
            }
        }
        if let shortest {
            Issue.record(
                "\(failures) of \(histories) histories disagree. Shortest: \(shortest.reason)\n\(shortest.log.joined(separator: "\n"))")
        }
    }
}
