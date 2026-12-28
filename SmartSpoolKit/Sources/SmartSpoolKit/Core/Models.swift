import Foundation

public enum Material {
    public static let presets = ["PLA", "PLA+", "PETG", "ABS", "ASA", "TPU", "Nylon", "PC", "PVA"]
}

/// One physical spool. Remaining weight is deliberately absent: it is derived from the ledger.
public struct Spool: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    /// Short human-readable identifier printed on labels, e.g. "SS-7F3K2Q".
    public var code: String
    public var manufacturer: String
    public var productName: String
    public var material: String
    public var colorName: String
    /// "#RRGGBB"
    public var colorHex: String
    public var diameterMM: Double
    public var originalNetWeight: Grams
    public var emptySpoolWeight: Grams?
    public var purchasePrice: Decimal?
    public var currency: String
    public var purchaseDate: Date?
    public var openedDate: Date?
    public var lastDriedDate: Date?
    public var nozzleTemperature: Int?
    public var bedTemperature: Int?
    public var location: String
    public var supplier: String
    public var productURL: String
    public var lot: String
    public var notes: String
    public var lowStockThreshold: Grams?
    public var isArchived: Bool
    /// Removed by the user (entry mistake or import rollback). Hidden, but history is retained.
    public var isVoided: Bool
    public var importBatchID: UUID?
    public var createdAt: Date
    /// Whether the reel was already part-used when added, so the amount entered was a statement of what
    /// was left. Kept from that moment: correcting the roll size later does not change it.
    public var addedPartUsed: Bool?

    public init(
        id: UUID = UUID(), code: String = "", manufacturer: String = "", productName: String = "",
        material: String = "PLA", colorName: String = "", colorHex: String = "#808080",
        diameterMM: Double = 1.75, originalNetWeight: Grams = Grams(1000), emptySpoolWeight: Grams? = nil,
        purchasePrice: Decimal? = nil, currency: String = "USD", purchaseDate: Date? = nil,
        openedDate: Date? = nil, lastDriedDate: Date? = nil, nozzleTemperature: Int? = nil,
        bedTemperature: Int? = nil, location: String = "", supplier: String = "", productURL: String = "",
        lot: String = "", notes: String = "", lowStockThreshold: Grams? = nil, isArchived: Bool = false,
        isVoided: Bool = false, importBatchID: UUID? = nil, createdAt: Date = Date()
    ) {
        self.id = id
        self.code = code
        self.manufacturer = manufacturer
        self.productName = productName
        self.material = material
        self.colorName = colorName
        self.colorHex = colorHex
        self.diameterMM = diameterMM
        self.originalNetWeight = originalNetWeight
        self.emptySpoolWeight = emptySpoolWeight
        self.purchasePrice = purchasePrice
        self.currency = currency
        self.purchaseDate = purchaseDate
        self.openedDate = openedDate
        self.lastDriedDate = lastDriedDate
        self.nozzleTemperature = nozzleTemperature
        self.bedTemperature = bedTemperature
        self.location = location
        self.supplier = supplier
        self.productURL = productURL
        self.lot = lot
        self.notes = notes
        self.lowStockThreshold = lowStockThreshold
        self.isArchived = isArchived
        self.isVoided = isVoided
        self.importBatchID = importBatchID
        self.createdAt = createdAt
    }

    public var displayName: String {
        let parts = [manufacturer, productName.isEmpty ? material : productName, colorName]
            .filter { !$0.isEmpty }
        return parts.isEmpty ? code : parts.joined(separator: " ")
    }

    /// Cost of `grams` of this spool, from its own purchase price and original net weight.
    public func materialCost(of grams: Grams) -> Decimal? {
        guard let purchasePrice, originalNetWeight.milligrams > 0 else { return nil }
        return purchasePrice * Decimal(grams.milligrams) / Decimal(originalNetWeight.milligrams)
    }
}

public enum LedgerKind: String, Codable, Sendable, CaseIterable {
    case initial, printCompleted, printFailed, manualAdjustment, weighing, maintenance, waste, correction, stockCount

    static var coveredNote: String { "Already included in the weighing" }

    /// A statement of what is physically on the spool, which therefore outranks older history.
    public var isCount: Bool { self == .weighing || self == .stockCount }

    public var title: String {
        switch self {
        case .initial: "Initial inventory"
        case .stockCount: "Remaining set by hand"
        case .printCompleted: "Completed print"
        case .printFailed: "Failed or canceled print"
        case .manualAdjustment: "Manual adjustment"
        case .weighing: "Weighed spool"
        case .maintenance: "Purge / maintenance"
        case .waste: "Material waste"
        case .correction: "Correction"
        }
    }

    /// Kinds that represent filament actually used up.
    public var isConsumption: Bool {
        switch self {
        case .printCompleted, .printFailed, .maintenance, .waste: true
        case .initial, .manualAdjustment, .weighing, .correction, .stockCount: false
        }
    }
}

/// How trustworthy a quantity is.
public enum Basis: String, Codable, Sendable, CaseIterable {
    /// From slicer estimates.
    case estimated
    /// From a physical scale.
    case measured
    /// Typed in by the user without a scale.
    case declared

    /// What an amount in a print being edited rests on. The scale tick is taken at its word, and an
    /// amount nobody touched otherwise keeps what it was recorded as.
    public static func forEditedAmount(measuredTicked: Bool, untouched: Bool, recorded: Basis) -> Basis {
        if measuredTicked { return .measured }
        return untouched && recorded != .measured ? recorded : .declared
    }

    public var title: String {
        switch self {
        case .estimated: "Estimated"
        case .measured: "Measured"
        case .declared: "Entered"
        }
    }
}

public struct LedgerEntry: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var spoolID: UUID
    public var kind: LedgerKind
    /// Signed change to the spool's remaining weight.
    public var delta: Grams
    public var basis: Basis
    public var date: Date
    public var note: String
    public var executionID: UUID?
    public var tool: Int?
    public var reversesID: UUID?
    public var grossWeight: Grams?

    public init(
        id: UUID = UUID(), spoolID: UUID, kind: LedgerKind, delta: Grams, basis: Basis, date: Date = Date(),
        note: String = "", executionID: UUID? = nil, tool: Int? = nil, reversesID: UUID? = nil,
        grossWeight: Grams? = nil
    ) {
        self.id = id
        self.spoolID = spoolID
        self.kind = kind
        self.delta = delta
        self.basis = basis
        self.date = date
        self.note = note
        self.executionID = executionID
        self.tool = tool
        self.reversesID = reversesID
        self.grossWeight = grossWeight
    }
}

/// Filament a slicer expects one tool (extruder / MMU channel) to use. `tool` is zero-based.
public struct ToolUsage: Identifiable, Hashable, Codable, Sendable {
    public var tool: Int
    public var grams: Grams?
    public var lengthMM: Double?
    public var volumeCM3: Double?
    public var material: String?
    public var profile: String?
    public var colorHex: String?
    public var nozzleTemperature: Int?
    public var bedTemperature: Int?
    public var cost: Double?
    public var id: Int { tool }

    public init(
        tool: Int, grams: Grams? = nil, lengthMM: Double? = nil, volumeCM3: Double? = nil,
        material: String? = nil, profile: String? = nil, colorHex: String? = nil,
        nozzleTemperature: Int? = nil, bedTemperature: Int? = nil, cost: Double? = nil
    ) {
        self.tool = tool
        self.grams = grams
        self.lengthMM = lengthMM
        self.volumeCM3 = volumeCM3
        self.material = material
        self.profile = profile
        self.colorHex = colorHex
        self.nozzleTemperature = nozzleTemperature
        self.bedTemperature = bedTemperature
        self.cost = cost
    }
}

public struct SliceMetadata: Hashable, Codable, Sendable {
    public var slicerName: String?
    public var slicerVersion: String?
    public var printerModel: String?
    public var estimatedSeconds: Int?
    public var tools: [ToolUsage]
    public var totalCost: Double?
    /// Things the importer could not determine, shown to the user.
    public var warnings: [String]
    /// The earliest this can have been printed: when the slicer wrote or exported the file.
    public var slicedAt: Date?

    public init(
        slicerName: String? = nil, slicerVersion: String? = nil, printerModel: String? = nil,
        estimatedSeconds: Int? = nil, tools: [ToolUsage] = [], totalCost: Double? = nil,
        warnings: [String] = []
    ) {
        self.slicerName = slicerName
        self.slicerVersion = slicerVersion
        self.printerModel = printerModel
        self.estimatedSeconds = estimatedSeconds
        self.tools = tools
        self.totalCost = totalCost
        self.warnings = warnings
    }

    public var totalGrams: Grams? {
        let known = tools.compactMap(\.grams)
        return known.isEmpty ? nil : known.total()
    }
}

public enum JobSource: String, Codable, Sendable {
    case manual, file, slicerHook
}

/// A sliced file (or a manually described print). Printing it creates `PrintExecution`s.
public struct PrintJob: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var fileName: String?
    /// SHA-256 of the imported file, used to reject duplicate imports.
    public var fileHash: String?
    public var source: JobSource
    public var metadata: SliceMetadata
    public var importedAt: Date

    public init(
        id: UUID = UUID(), name: String, fileName: String? = nil, fileHash: String? = nil,
        source: JobSource = .manual, metadata: SliceMetadata = SliceMetadata(), importedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.fileName = fileName
        self.fileHash = fileHash
        self.source = source
        self.metadata = metadata
        self.importedAt = importedAt
    }
}

public enum ExecutionState: String, Codable, Sendable, CaseIterable {
    case imported, planned, printing, completed, failed, canceled

    public var title: String { rawValue.capitalized }
    public var isFinished: Bool { self == .completed || self == .failed || self == .canceled }

    /// Legal forward transitions. Leaving a finished state is only possible through `reopen`,
    /// which reverses the ledger entries first.
    public func canTransition(to next: ExecutionState) -> Bool {
        switch self {
        case .imported: next != .imported
        case .planned: next == .printing || next.isFinished
        case .printing: next == .planned || next.isFinished
        case .completed, .failed, .canceled: false
        }
    }
}

public struct ToolAssignment: Hashable, Codable, Sendable {
    public var tool: Int
    public var spoolID: UUID
    public init(tool: Int, spoolID: UUID) {
        self.tool = tool
        self.spoolID = spoolID
    }
}

/// One physical print attempt.
public struct PrintExecution: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var jobID: UUID
    /// 1 for the first print of a job, 2 for the next, …
    public var number: Int
    public var state: ExecutionState
    public var assignments: [ToolAssignment]
    public var createdAt: Date
    public var startedAt: Date?
    public var finishedAt: Date?
    public var printerID: UUID?
    /// The printer's number for the print, used to avoid confusing two different prints.
    public var printerJobID: Int?
    public var note: String
    /// Incremented each time a finished execution is reopened or corrected.
    public var revision: Int
    /// Set when corrected to differ from the job, which other prints of the same file share.
    public var nameOverride: String?
    public var secondsOverride: Int?
    /// Set while the user has deleted this print. `removedUses` is what restoring it takes again.
    public var deletedAt: Date?
    public var removedUses: [RemovedUse]?

    public init(
        id: UUID = UUID(), jobID: UUID, number: Int = 1, state: ExecutionState = .imported,
        assignments: [ToolAssignment] = [], createdAt: Date = Date(), startedAt: Date? = nil,
        finishedAt: Date? = nil, printerID: UUID? = nil, printerJobID: Int? = nil, note: String = "",
        revision: Int = 0
    ) {
        self.id = id
        self.jobID = jobID
        self.number = number
        self.state = state
        self.assignments = assignments
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.printerID = printerID
        self.printerJobID = printerJobID
        self.note = note
        self.revision = revision
    }

    public func spoolID(forTool tool: Int) -> UUID? {
        assignments.first { $0.tool == tool }?.spoolID
    }
}

/// What a deleted print had used with one tool.
public struct RemovedUse: Hashable, Codable, Sendable {
    public var tool: Int
    public var spoolID: UUID
    public var grams: Grams
    public var basis: Basis
    /// Whether a count already allowed for it, so restoring must not take it again.
    public var covered: Bool
    /// The count that allowed for it, which may be undone while the print is deleted.
    public var countID: UUID?
}

/// Confirmed filament use for one tool when finishing an execution.
public struct Consumption: Hashable, Sendable {
    public var tool: Int
    public var spoolID: UUID
    public var grams: Grams
    public var basis: Basis
    /// Whether the spool was counted (weighed or set by hand) after this print, so the count already
    /// includes it. `nil` means nobody has said; the store refuses to guess when it matters.
    public var coveredByWeighing: Bool?
    public init(tool: Int, spoolID: UUID, grams: Grams, basis: Basis, coveredByWeighing: Bool? = nil) {
        self.tool = tool
        self.spoolID = spoolID
        self.grams = grams
        self.basis = basis
        self.coveredByWeighing = coveredByWeighing
    }
}

public enum PrinterAuthentication: String, Codable, Sendable, CaseIterable {
    case apiKey, password
}

public enum PrinterKind: String, Codable, Sendable, CaseIterable {
    case prusaLink, flashforge
}

/// Connection details. The secret lives in the Keychain, never here.
public struct Printer: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var host: String
    public var authentication: PrinterAuthentication
    public var username: String
    public var model: String
    public var notes: String
    /// Missing in printers saved before Flashforge support, which were all PrusaLink.
    public var kind: PrinterKind?
    /// Flashforge only.
    public var serialNumber: String?

    public var connection: PrinterKind { kind ?? .prusaLink }

    public init(
        id: UUID = UUID(), name: String = "", host: String = "",
        authentication: PrinterAuthentication = .password, username: String = "maker",
        model: String = "", notes: String = "", kind: PrinterKind? = nil, serialNumber: String? = nil
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.authentication = authentication
        self.username = username
        self.model = model
        self.notes = notes
        self.kind = kind
        self.serialNumber = serialNumber
    }
}

public struct AppSettings: Hashable, Codable, Sendable {
    public var lowStockThreshold: Grams
    public var currency: String

    public init(lowStockThreshold: Grams = Grams(150), currency: String = "USD") {
        self.lowStockThreshold = lowStockThreshold
        self.currency = currency
    }
}

public struct ImportBatch: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var fileName: String
    public var date: Date
    public var spoolCount: Int
    public var rolledBackAt: Date?

    public init(id: UUID = UUID(), fileName: String, date: Date = Date(), spoolCount: Int, rolledBackAt: Date? = nil) {
        self.id = id
        self.fileName = fileName
        self.date = date
        self.spoolCount = spoolCount
        self.rolledBackAt = rolledBackAt
    }
}

public enum InventoryError: LocalizedError, Equatable {
    case notFound(String)
    case invalid(String)
    case insufficient(spool: String, needed: Grams, available: Grams)
    case invalidTransition(from: ExecutionState, to: ExecutionState)
    case alreadyReversed
    case database(String)
    case incompatibleDatabase(String)
    case upgradeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let what): "\(what) could not be found."
        case .invalid(let message): message
        case .insufficient(let spool, let needed, let available):
            "\(spool) has \(available.formatted) left, but \(needed.formatted) is needed. "
                + "Weigh the spool or correct its remaining weight first."
        case .invalidTransition(let from, let to): "A \(from.title.lowercased()) print cannot become \(to.title.lowercased())."
        case .alreadyReversed: "That entry has already been reversed."
        case .database(let message): "The inventory database reported an error: \(message)"
        case .incompatibleDatabase(let message): message
        case .upgradeFailed(let message):
            "Your inventory could not be upgraded for this version of SmartSpool. Nothing was changed, so the "
                + "version you had before can still open it. (\(message))"
        }
    }
}
