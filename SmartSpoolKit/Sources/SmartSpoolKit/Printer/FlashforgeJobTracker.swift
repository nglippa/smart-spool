import Foundation

/// Flashforge printers report no job number, so this decides whether two statuses describe the same print
/// and gives each print a number. `PrintObserver` does the rest.
///
/// When it cannot tell, it says "a different print". That costs at most an extra question to the user,
/// where saying "the same print" could let one print's result be recorded against another.
public struct FlashforgeJobTracker: Sendable, Codable, Equatable {
    private struct Run: Sendable, Codable, Equatable {
        var id: Int
        var fileName: String?
        var duration: Int?
        var layer: Int?
        var lastSeen: Date
        var ended = false
    }

    /// Longer without news than this and the print must also have advanced to count as the same one.
    static let silenceLimit: TimeInterval = 600
    /// How far the elapsed seconds may appear to step backwards between two polls.
    static let durationSlack = 60

    private var run: Run?
    private var lastID = 0

    public init() {}

    /// The same status with `jobID` set when it belongs to a print.
    public mutating func identify(_ status: PrinterStatus, at date: Date = Date()) -> PrinterStatus {
        var result = status
        result.jobID = nil
        switch status.state {
        case .printing, .paused:
            if var current = run, !current.ended, continues(current, status, at: date) {
                current.fileName = status.fileName ?? current.fileName
                current.duration = status.timePrinting ?? current.duration
                current.layer = status.layer ?? current.layer
                current.lastSeen = date
                run = current
                result.jobID = current.id
            } else {
                result.jobID = begin(status, at: date)
            }
        case .busy:
            // Heating, levelling or a transfer never starts a print; it can only belong to a running one.
            if let current = run, !current.ended, continues(current, status, at: date) {
                result.jobID = current.id
            }
        case .finished, .stopped, .error:
            guard var current = run else { break }
            if current.ended {
                // The printer keeps showing the result until someone clears it.
                if sameFile(current, status) { result.jobID = current.id }
            } else if sameFile(current, status), plausibleEnd(current, status, at: date) {
                current.ended = true
                run = current
                result.jobID = current.id
            } else {
                // The remembered print ended unseen; this result belongs to some other one.
                result.jobID = begin(status, at: date)
                run?.ended = true
            }
        case .idle, .ready:
            run?.ended = true
        case .attention, .unknown:
            break
        }
        return result
    }

    private mutating func begin(_ status: PrinterStatus, at date: Date) -> Int {
        // Taken from the clock so numbers are not reused if this state is ever lost.
        lastID = max(lastID + 1, Int(date.timeIntervalSince1970))
        run = Run(
            id: lastID, fileName: status.fileName, duration: status.timePrinting, layer: status.layer, lastSeen: date)
        return lastID
    }

    private func sameFile(_ run: Run, _ status: PrinterStatus) -> Bool {
        guard let old = run.fileName, let new = status.fileName else { return true }
        return old == new
    }

    private func continues(_ run: Run, _ status: PrinterStatus, at date: Date) -> Bool {
        guard sameFile(run, status) else { return false }
        // A layer may read one lower after a pause; more than that is a restart.
        if let old = run.layer, let new = status.layer, new < old - 1 { return false }
        guard let old = run.duration, let new = status.timePrinting else { return true }
        if new < old - Self.durationSlack { return false }
        // After a long silence the same print has kept running. Half the silence allows for pauses.
        let silence = date.timeIntervalSince(run.lastSeen)
        if silence > Self.silenceLimit, status.state == .printing, Double(new - old) < silence / 2 { return false }
        return true
    }

    private func plausibleEnd(_ run: Run, _ status: PrinterStatus, at date: Date) -> Bool {
        // Soon after a running status, this can only be that print, whatever the counters now read.
        if date.timeIntervalSince(run.lastSeen) <= Self.silenceLimit { return true }
        guard let old = run.duration, let new = status.timePrinting else { return true }
        return new >= old - Self.durationSlack
    }
}
