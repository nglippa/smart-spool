import Foundation
import Observation
import SmartSpoolKit

/// Something a printer reported that the user may want to act on. Acting is always manual.
struct PrinterSuggestion: Identifiable, Codable, Hashable {
    var id = UUID()
    var printerID: UUID
    var jobID: Int
    var fileName: String?
    var kind: Kind
    var date = Date()

    enum Kind: String, Codable {
        case started, finished, stopped, failed, ambiguous
    }
}

enum PrinterReading: Equatable {
    case checking
    case online(PrinterStatus)
    case offline(String)
}

/// Polls configured printers (read only) and remembers what it saw across restarts.
@MainActor @Observable
final class PrinterMonitor {
    private struct Saved: Codable {
        var observers: [UUID: PrintObserver] = [:]
        var suggestions: [PrinterSuggestion] = []
    }

    private(set) var readings: [UUID: PrinterReading] = [:]
    private(set) var suggestions: [PrinterSuggestion] = []
    private var observers: [UUID: PrintObserver] = [:]
    private var secrets: [UUID: String] = [:]
    private var stateFile: URL?

    func load(from file: URL) {
        stateFile = file
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data)
        else { return }
        observers = saved.observers
        suggestions = saved.suggestions
    }

    private func persist() {
        guard let stateFile else { return }
        let saved = Saved(observers: observers, suggestions: suggestions)
        try? JSONEncoder().encode(saved).write(to: stateFile, options: .atomic)
    }

    func dismiss(_ suggestion: PrinterSuggestion) {
        suggestions.removeAll { $0.id == suggestion.id }
        persist()
    }

    /// Drops reports about a print the user has now recorded.
    func resolve(_ execution: PrintExecution, job: PrintJob?) {
        suggestions.removeAll { suggestion in
            if suggestion.printerID == execution.printerID && suggestion.jobID == execution.printerJobID { return true }
            guard let file = suggestion.fileName, let job else { return false }
            let names = [job.name, job.fileName].compactMap { $0.map(Self.stem) }
            return suggestion.date >= execution.createdAt && names.contains(Self.stem(file))
        }
        persist()
    }

    static func stem(_ name: String) -> String {
        var result = name.lowercased()
        for suffix in [".bgcode", ".gcode", ".gco"] where result.hasSuffix(suffix) {
            result.removeLast(suffix.count)
        }
        return result
    }

    func forget(_ printerID: UUID) {
        readings[printerID] = nil
        observers[printerID] = nil
        secrets[printerID] = nil
        suggestions.removeAll { $0.printerID == printerID }
        persist()
    }

    func secretChanged(_ printerID: UUID) { secrets[printerID] = nil }

    private func secret(for printer: Printer) throws -> String {
        if let cached = secrets[printer.id] { return cached }
        let value = try Keychain.secret(for: printer.id) ?? ""
        secrets[printer.id] = value
        return value
    }

    func poll(_ printers: [Printer]) async {
        for printer in printers {
            if readings[printer.id] == nil { readings[printer.id] = .checking }
            do {
                let client = try PrusaLinkClient(printer: printer, secret: secret(for: printer))
                let status = try await client.status()
                readings[printer.id] = .online(status)
                var observer = observers[printer.id] ?? PrintObserver()
                let before = observer
                if let event = observer.observe(status) { add(event, printer: printer.id) }
                if observer != before {
                    observers[printer.id] = observer
                    persist()
                }
            } catch {
                readings[printer.id] = .offline(error.localizedDescription)
            }
        }
    }

    private func add(_ event: PrinterEvent, printer: UUID) {
        let (kind, jobID, fileName): (PrinterSuggestion.Kind, Int, String?) =
            switch event {
            case .started(let id, let name): (.started, id, name)
            case .finished(let id, let name): (.finished, id, name)
            case .stopped(let id, let name): (.stopped, id, name)
            case .failed(let id, let name): (.failed, id, name)
            case .ambiguous(let id, let name): (.ambiguous, id, name)
            }
        // A newer report about a job replaces the older one.
        suggestions.removeAll { $0.printerID == printer && $0.jobID == jobID }
        suggestions.append(PrinterSuggestion(printerID: printer, jobID: jobID, fileName: fileName, kind: kind))
        suggestions = Array(suggestions.suffix(20))
        persist()
    }
}
