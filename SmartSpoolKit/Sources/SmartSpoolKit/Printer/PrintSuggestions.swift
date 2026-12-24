import Foundation

/// Something a printer reported that the user may want to act on. Acting is always manual.
public struct PrinterSuggestion: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var printerID: UUID
    public var jobID: Int
    public var fileName: String?
    public var kind: Kind
    public var date: Date

    public enum Kind: String, Codable, Sendable {
        case started, finished, stopped, failed, ambiguous
    }

    public init(printerID: UUID, jobID: Int, fileName: String?, kind: Kind, date: Date = Date()) {
        id = UUID()
        self.printerID = printerID
        self.jobID = jobID
        self.fileName = fileName
        self.kind = kind
        self.date = date
    }
}

/// Which print a report is about. A wrong answer here would deduct filament for the wrong print,
/// so anything uncertain stays unmatched.
public enum PrintMatching {
    /// How far back a recorded print with the same name is worth warning about.
    static let recentWindow: TimeInterval = 48 * 3600

    static func stem(_ name: String) -> String {
        var result = name.lowercased()
        for suffix in [".bgcode", ".gcode", ".gco"] where result.hasSuffix(suffix) {
            result.removeLast(suffix.count)
        }
        return result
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
        if snapshot.executions.contains(where: { isLinked($0, to: report) }) { return nil }
        guard let name = report.fileName.map(stem) else { return nil }
        let candidates = open.filter {
            // A report can never refer to a print queued after it arrived.
            $0.printerJobID == nil && $0.createdAt <= report.date && isNamed(snapshot.job($0.jobID), name)
        }
        return candidates.count == 1 ? candidates[0] : nil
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
