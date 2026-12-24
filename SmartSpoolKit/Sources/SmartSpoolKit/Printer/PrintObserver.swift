import Foundation

public enum PrinterEvent: Equatable, Sendable, Codable {
    case started(jobID: Int, fileName: String?)
    case finished(jobID: Int, fileName: String?)
    case stopped(jobID: Int, fileName: String?)
    case failed(jobID: Int, fileName: String?)
    /// The print ended but SmartSpool did not see how.
    case ambiguous(jobID: Int, fileName: String?)
}

/// Turns successive printer statuses into suggestions. Persist it so a restart forgets nothing.
public struct PrintObserver: Sendable, Codable, Equatable {
    private struct Job: Sendable, Codable, Equatable {
        var id: Int
        var fileName: String?
        /// A terminal event has been reported.
        var resolved = false
    }

    private var job: Job?
    private var queue: [PrinterEvent] = []

    public init() {}

    /// Returns one event at a time; a status producing two delivers the second on the next call.
    public mutating func observe(_ status: PrinterStatus) -> PrinterEvent? {
        record(status)
        return queue.isEmpty ? nil : queue.removeFirst()
    }

    private mutating func record(_ status: PrinterStatus) {
        switch status.state {
        case .printing, .paused, .attention, .busy:
            // Busy or attention without a job says nothing about a print.
            guard let id = status.jobID else { return }
            if var current = job, current.id == id {
                // A reused id with another file is a new print.
                if current.resolved, let old = current.fileName, let new = status.fileName, old != new {
                    start(id, status.fileName)
                    return
                }
                current.fileName = status.fileName ?? current.fileName
                job = current
            } else {
                abandon()
                start(id, status.fileName)
            }
        case .finished, .stopped, .error:
            if let id = status.jobID, let current = job, current.id != id {
                // A job that was never seen running: nothing to claim about it.
                abandon()
                job = Job(id: id, fileName: status.fileName, resolved: true)
                return
            }
            guard var current = job, !current.resolved else { return }
            current.fileName = status.fileName ?? current.fileName
            current.resolved = true
            job = current
            switch status.state {
            case .finished: queue.append(.finished(jobID: current.id, fileName: current.fileName))
            case .stopped: queue.append(.stopped(jobID: current.id, fileName: current.fileName))
            default: queue.append(.failed(jobID: current.id, fileName: current.fileName))
            }
        case .idle, .ready:
            abandon()
        case .unknown:
            break
        }
    }

    private mutating func start(_ id: Int, _ fileName: String?) {
        job = Job(id: id, fileName: fileName)
        queue.append(.started(jobID: id, fileName: fileName))
    }

    /// The remembered print is over without a terminal state having been seen.
    private mutating func abandon() {
        guard var current = job, !current.resolved else { return }
        current.resolved = true
        job = current
        queue.append(.ambiguous(jobID: current.id, fileName: current.fileName))
    }
}
