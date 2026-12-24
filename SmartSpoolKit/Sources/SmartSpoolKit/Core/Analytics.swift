import Foundation

/// Amounts in different currencies are never added together.
public struct Money: Hashable, Sendable {
    public private(set) var amounts: [String: Decimal] = [:]
    public init() {}

    public mutating func add(_ amount: Decimal, _ currency: String) {
        amounts[currency, default: 0] += amount
    }

    public var formatted: String {
        guard !amounts.isEmpty else { return "—" }
        return amounts.sorted { $0.key < $1.key }
            .map { $0.value.formatted(.currency(code: $0.key)) }
            .joined(separator: " + ")
    }
}

public enum StockStatus: String, Sendable, CaseIterable {
    case inStock, low, depleted, archived

    public var title: String {
        switch self {
        case .inStock: "In stock"
        case .low: "Low"
        case .depleted: "Empty"
        case .archived: "Archived"
        }
    }
}

public struct GroupTotal: Identifiable, Hashable, Sendable {
    public var name: String
    public var grams: Grams
    public var count: Int
    public var id: String { name }
    public init(name: String, grams: Grams, count: Int) {
        self.name = name
        self.grams = grams
        self.count = count
    }
}

public struct PeriodTotal: Identifiable, Hashable, Sendable {
    public var start: Date
    public var successful: Grams
    public var wasted: Grams
    public var id: Date { start }
}

extension LibrarySnapshot {
    public var visibleSpools: [Spool] { spools.filter { !$0.isVoided } }
    public var activeSpools: [Spool] { spools.filter { !$0.isVoided && !$0.isArchived } }

    public func threshold(for spool: Spool) -> Grams { spool.lowStockThreshold ?? settings.lowStockThreshold }

    public func status(of spool: Spool) -> StockStatus {
        if spool.isArchived { return .archived }
        let left = remaining(spool.id)
        if left <= .zero { return .depleted }
        return left <= threshold(for: spool) ? .low : .inStock
    }

    /// 0...1, capped for overfilled spools.
    public func fraction(of spool: Spool) -> Double {
        guard spool.originalNetWeight > .zero else { return 0 }
        return min(max(remaining(spool.id).value / spool.originalNetWeight.value, 0), 1)
    }

    public var activeSpoolCount: Int { activeSpools.count { remaining($0.id) > .zero } }
    public var totalRemaining: Grams { activeSpools.map { remaining($0.id) }.total() }

    public var lowStockSpools: [Spool] {
        activeSpools.filter { status(of: $0) == .low || status(of: $0) == .depleted }
            .sorted { remaining($0.id) < remaining($1.id) }
    }

    /// Value of the filament still on active spools, and how many spools lack a price.
    public var inventoryValue: (money: Money, unpriced: Int) {
        var money = Money()
        var unpriced = 0
        for spool in activeSpools where remaining(spool.id) > .zero {
            if let cost = spool.materialCost(of: remaining(spool.id)) {
                money.add(cost, spool.currency)
            } else {
                unpriced += 1
            }
        }
        return (money, unpriced)
    }

    /// Everything ever paid for spools still on record.
    public var totalExpenditure: Money {
        var money = Money()
        for spool in visibleSpools {
            if let price = spool.purchasePrice { money.add(price, spool.currency) }
        }
        return money
    }

    /// Consumption entries that have not been reversed, within `interval` when given.
    public func consumption(in interval: DateInterval? = nil) -> [LedgerEntry] {
        let reversed = reversedEntryIDs
        // Removed spools still count: the filament was used.
        return ledger.filter { entry in
            entry.kind.isConsumption && !reversed.contains(entry.id)
                && (interval.map { entry.date >= $0.start && entry.date < $0.end } ?? true)
        }
    }

    /// Spools whose current count might already include a print that is about to be recorded. A count
    /// includes a print that ran before it, and the only proof a print ran afterwards is that its file
    /// did not exist yet. Pass `nil` for a print being entered by hand.
    public func spoolsNeedingCountAnswer(executionID: UUID?) -> Set<UUID> {
        let execution = executions.first { $0.id == executionID }
        let earliest = execution.flatMap { job($0.jobID)?.metadata.slicedAt } ?? .distantPast
        return Set(standingCounts.filter { $0.date >= earliest }.map(\.spoolID))
    }

    /// The latest statement of what was on a spool, and what it said was left.
    public func latestCount(_ spoolID: UUID) -> (entry: LedgerEntry, remaining: Grams)? {
        guard let entry = standingCounts.last(where: { $0.spoolID == spoolID }) else { return nil }
        let upTo = ledger.prefix { $0.id != entry.id }.filter { $0.spoolID == spoolID }
        return (entry, upTo.map(\.delta).total() + entry.delta)
    }

    /// Weighings, set amounts, and spools that were added already part-used. Oldest first.
    private var standingCounts: [LedgerEntry] {
        let reversed = reversedEntryIDs
        let byID = Dictionary(spools.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ledger.filter { entry in
            guard !reversed.contains(entry.id) else { return false }
            if entry.kind.isCount { return true }
            guard entry.kind == .initial, let spool = byID[entry.spoolID] else { return false }
            // Spools saved before this was recorded are judged by their roll size.
            return spool.addedPartUsed ?? (entry.delta != spool.originalNetWeight)
        }
    }

    public func cost(of entries: [LedgerEntry]) -> Money {
        let byID = Dictionary(uniqueKeysWithValues: spools.map { ($0.id, $0) })
        var money = Money()
        for entry in entries {
            if let spool = byID[entry.spoolID], let cost = spool.materialCost(of: -entry.delta) {
                money.add(cost, spool.currency)
            }
        }
        return money
    }

    /// Material cost of one finished print. `nil` until something has been deducted.
    public func cost(ofExecution id: UUID) -> Money? {
        let entries = consumption().filter { $0.executionID == id }
        return entries.isEmpty ? nil : cost(of: entries)
    }

    public func used(byExecution id: UUID) -> Grams {
        consumption().filter { $0.executionID == id }.map { -$0.delta }.total()
    }

    private func grouped(_ entries: [LedgerEntry], by key: (Spool) -> String) -> [GroupTotal] {
        let byID = Dictionary(uniqueKeysWithValues: spools.map { ($0.id, $0) })
        var totals: [String: (Grams, Int)] = [:]
        for entry in entries {
            guard let spool = byID[entry.spoolID] else { continue }
            let name = key(spool).isEmpty ? "Unspecified" : key(spool)
            let current = totals[name] ?? (.zero, 0)
            totals[name] = (current.0 - entry.delta, current.1 + 1)
        }
        return totals.map { GroupTotal(name: $0.key, grams: $0.value.0, count: $0.value.1) }
            .sorted { $0.grams == $1.grams ? $0.name < $1.name : $0.grams > $1.grams }
    }

    public func consumptionByMaterial(in interval: DateInterval? = nil) -> [GroupTotal] {
        grouped(consumption(in: interval), by: \.material)
    }

    public func consumptionByManufacturer(in interval: DateInterval? = nil) -> [GroupTotal] {
        grouped(consumption(in: interval), by: \.manufacturer)
    }

    /// Remaining filament on active spools per material.
    public var inventoryByMaterial: [GroupTotal] {
        var totals: [String: (Grams, Int)] = [:]
        for spool in activeSpools where remaining(spool.id) > .zero {
            let current = totals[spool.material] ?? (.zero, 0)
            totals[spool.material] = (current.0 + remaining(spool.id), current.1 + 1)
        }
        return totals.map { GroupTotal(name: $0.key, grams: $0.value.0, count: $0.value.1) }
            .sorted { $0.grams == $1.grams ? $0.name < $1.name : $0.grams > $1.grams }
    }

    /// Consumption bucketed by calendar period, including empty buckets.
    public func consumptionOverTime(
        by component: Calendar.Component, count: Int, now: Date = Date(), calendar: Calendar = .current
    ) -> [PeriodTotal] {
        guard let current = calendar.dateInterval(of: component, for: now) else { return [] }
        return (0..<count).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: component, value: -offset, to: current.start),
                let interval = calendar.dateInterval(of: component, for: day)
            else { return nil }
            let entries = consumption(in: interval)
            let successful = entries.filter { $0.kind == .printCompleted }.map { -$0.delta }.total()
            let all = entries.map { -$0.delta }.total()
            return PeriodTotal(start: interval.start, successful: successful, wasted: all - successful)
        }
    }

    /// Filament lost to failed prints and recorded waste (maintenance purges excluded).
    public var wastedFilament: [LedgerEntry] {
        consumption().filter { $0.kind == .printFailed || $0.kind == .waste }
    }

    /// Slicer-estimated time of completed prints.
    public var completedPrintSeconds: Int {
        executions.filter { $0.state == .completed }
            .compactMap { job($0.jobID)?.metadata.estimatedSeconds }
            .reduce(0, +)
    }
}

/// A yes-or-no answer that only applies to the spool it was given about.
public struct CountAnswer: Equatable, Sendable {
    private var spoolID: UUID?
    private var included: Bool?
    public init() {}
    public subscript(spool: UUID?) -> Bool? {
        get { spool != nil && spool == spoolID ? included : nil }
        set { (spoolID, included) = (spool, newValue) }
    }
}
