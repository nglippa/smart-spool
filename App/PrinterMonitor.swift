import Foundation
import Observation
import SmartSpoolKit

enum PrinterReading: Equatable {
    case checking
    case online(PrinterStatus)
    case offline(String)
}

/// Polls configured printers (read only) and remembers what it saw across restarts.
@MainActor @Observable
final class PrinterMonitor {
    private(set) var readings: [UUID: PrinterReading] = [:]
    private var log = PrinterLog()
    private var secrets: [UUID: String] = [:]
    private var stateFile: URL?

    var suggestions: [PrinterSuggestion] { log.suggestions }

    func load(from file: URL) {
        stateFile = file
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(PrinterLog.self, from: data)
        else { return }
        log = saved
    }

    private func persist() {
        guard let stateFile else { return }
        try? JSONEncoder().encode(log).write(to: stateFile, options: .atomic)
    }

    func dismiss(_ suggestion: PrinterSuggestion) {
        log.suggestions.removeAll { $0.id == suggestion.id }
        persist()
    }

    /// Drops reports about a print the user has now recorded.
    func resolve(_ execution: PrintExecution, job: PrintJob?) {
        log.suggestions = PrintMatching.reports(log.suggestions, after: execution, job: job)
        persist()
    }

    func forget(_ printerID: UUID) {
        readings[printerID] = nil
        secrets[printerID] = nil
        log.forget(printerID)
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
                let client = try printer.client(secret: secret(for: printer))
                let status = try await client.status()
                let before = log
                readings[printer.id] = .online(log.record(status, from: printer))
                if log != before { persist() }
            } catch {
                readings[printer.id] = .offline(error.localizedDescription)
            }
        }
    }
}
