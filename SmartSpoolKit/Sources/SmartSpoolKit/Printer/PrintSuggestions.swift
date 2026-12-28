import Foundation

/// Something a printer reported that the user may want to act on. Acting is always manual.
public struct PrinterSuggestion: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var printerID: UUID
    public var jobID: Int
    public var fileName: String?
    public var kind: Kind
    public var date: Date
    public var estimatedGrams: Double?
    /// 0 to 1, how far the print had got.
    public var progress: Double?

    public enum Kind: String, Codable, Sendable {
        case started, finished, stopped, failed, ambiguous
    }

    public init(
        printerID: UUID, jobID: Int, fileName: String?, kind: Kind, date: Date = Date(), estimatedGrams: Double? = nil,
        progress: Double? = nil
    ) {
        id = UUID()
        self.printerID = printerID
        self.jobID = jobID
        self.fileName = fileName
        self.kind = kind
        self.date = date
        self.estimatedGrams = estimatedGrams
        self.progress = progress
    }
}

/// Everything remembered about the printers: what was last seen of each and what is waiting for the user.
/// Saved between launches, so decoding must keep accepting what earlier versions wrote.
public struct PrinterLog: Codable, Sendable, Equatable {
    static let suggestionLimit = 20

    private var observers: [UUID: PrintObserver] = [:]
    public var suggestions: [PrinterSuggestion] = []
    /// Absent in state saved before Flashforge support.
    private var trackers: [UUID: FlashforgeJobTracker]?

    public init() {}

    /// Takes one status from a printer and returns it with its print number filled in.
    @discardableResult
    public mutating func record(_ status: PrinterStatus, from printer: Printer, at date: Date = Date())
        -> PrinterStatus
    {
        var status = status
        if printer.connection == .flashforge {
            var tracker = trackers?[printer.id] ?? FlashforgeJobTracker()
            status = tracker.identify(status, at: date)
            trackers = (trackers ?? [:]).merging([printer.id: tracker]) { $1 }
        }
        var observer = observers[printer.id] ?? PrintObserver()
        if let event = observer.observe(status) { add(event, printer: printer.id, status: status, date: date) }
        observers[printer.id] = observer
        return status
    }

    public mutating func forget(_ printerID: UUID) {
        observers[printerID] = nil
        trackers?[printerID] = nil
        suggestions.removeAll { $0.printerID == printerID }
    }

    private mutating func add(_ event: PrinterEvent, printer: UUID, status: PrinterStatus, date: Date) {
        let (kind, jobID, fileName): (PrinterSuggestion.Kind, Int, String?) =
            switch event {
            case .started(let id, let name): (.started, id, name)
            case .finished(let id, let name): (.finished, id, name)
            case .stopped(let id, let name): (.stopped, id, name)
            case .failed(let id, let name): (.failed, id, name)
            case .ambiguous(let id, let name): (.ambiguous, id, name)
            }
        // A newer report about a print replaces the older one, but keeps what only the older one knew.
        let earlier = suggestions.last { $0.printerID == printer && $0.jobID == jobID }
        // A report about a print that is over may arrive with the next print's figures.
        let current = status.jobID == jobID ? status : nil
        let reached = current?.progress.flatMap { $0 > 0 && $0 < 1 ? $0 : nil }
        suggestions.removeAll { $0.printerID == printer && $0.jobID == jobID }
        suggestions.append(
            PrinterSuggestion(
                printerID: printer, jobID: jobID, fileName: fileName, kind: kind, date: date,
                estimatedGrams: current?.estimatedGrams ?? earlier?.estimatedGrams,
                progress: reached ?? earlier?.progress))
        suggestions = Array(suggestions.suffix(Self.suggestionLimit))
    }
}

/// Which print a report is about. A wrong answer here would deduct filament for the wrong print,
/// so anything uncertain stays unmatched.
public enum PrintMatching {
    /// How far back a recorded print with the same name is worth warning about.
    static let recentWindow: TimeInterval = 48 * 3600

    static func stem(_ name: String) -> String {
        printName(name).lowercased()
    }

    /// The file name without the endings slicers and printers add.
    public static func printName(_ fileName: String) -> String {
        var result = fileName
        // Outer endings first, so that "part.gcode.3mf" loses both.
        for suffix in [".pp", ".3mf", ".gx", ".bgcode", ".gcode", ".gco"] where result.lowercased().hasSuffix(suffix) {
            result.removeLast(suffix.count)
        }
        return result.isEmpty ? fileName : result
    }

    private static func isNamed(_ job: PrintJob?, _ name: String) -> Bool {
        guard let job else { return false }
        return stem(job.name) == name || job.fileName.map(stem) == name
    }

    private static func isLinked(_ execution: PrintExecution, to report: PrinterSuggestion) -> Bool {
        execution.printerID == report.printerID && execution.printerJobID == report.jobID
    }

    /// The one open print this report clearly refers to, or nil when it is uncertain.
    public static func openPrint(for report: PrinterSuggestion, in snapshot: LibrarySnapshot) -> PrintExecution? {
        let open = snapshot.executions.filter { !$0.state.isFinished }
        if let linked = open.first(where: { isLinked($0, to: report) }) { return linked }
        // A deleted print was still dealt with; its report must not be offered again.
        if (snapshot.executions + snapshot.deletedExecutions).contains(where: { isLinked($0, to: report) }) { return nil }
        guard let name = report.fileName.map(stem) else { return nil }
        let candidates = open.filter {
            // A report can never refer to a print queued after it arrived.
            $0.printerJobID == nil && $0.createdAt <= report.date && isNamed(snapshot.job($0.jobID), name)
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    /// Whether this report may be recorded as a new print. Not while a print that could be the same one is
    /// waiting, nor once the report's own print is recorded: either could deduct one physical print twice.
    public static func canRecordAsNew(_ report: PrinterSuggestion, in snapshot: LibrarySnapshot) -> Bool {
        if (snapshot.executions + snapshot.deletedExecutions).contains(where: { isLinked($0, to: report) }) { return false }
        guard let name = report.fileName.map(stem) else { return true }
        return !snapshot.executions.contains {
            !$0.state.isFinished && $0.printerJobID == nil && isNamed(snapshot.job($0.jobID), name)
        }
    }

    /// A print that may be the one reported and has already been recorded, so confirming the report
    /// against another could deduct the same physical print twice.
    public static func alreadyRecorded(for report: PrinterSuggestion, in snapshot: LibrarySnapshot) -> PrintExecution? {
        let finished = snapshot.executions.filter { $0.state.isFinished }
        if let linked = finished.first(where: { isLinked($0, to: report) }) { return linked }
        guard let name = report.fileName.map(stem) else { return nil }
        return finished.first { execution in
            guard execution.printerJobID == nil, let finishedAt = execution.finishedAt else { return false }
            return abs(report.date.timeIntervalSince(finishedAt)) <= recentWindow
                && isNamed(snapshot.job(execution.jobID), name)
        }
    }

    /// The reports left after the user records a print: those linked to it go, and at most one
    /// unlinked report of the same name. Other printers' reports and later reprints stay.
    public static func reports(
        _ reports: [PrinterSuggestion], after execution: PrintExecution, job: PrintJob?
    ) -> [PrinterSuggestion] {
        var remaining = reports.filter { !isLinked(execution, to: $0) }
        guard remaining.count == reports.count, execution.printerJobID == nil else { return remaining }
        if let index = remaining.firstIndex(where: { report in
            guard let name = report.fileName.map(stem), report.kind != .started else { return false }
            return report.date >= execution.createdAt && isNamed(job, name)
        }) {
            remaining.remove(at: index)
        }
        return remaining
    }
}
