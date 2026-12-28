import AppKit
import SmartSpoolKit
import UniformTypeIdentifiers

extension AppModel {
    static let sliceExtensions = ["gcode", "gco", "g", "bgcode", "3mf", "pp"]
    static let spreadsheetExtensions = ["csv", "tsv", "txt", "xlsx", "xls", "numbers", "ods", "gsheet"]

    func chooseSliceFiles(for spool: UUID? = nil) {
        let panel = NSOpenPanel()
        panel.message = "Choose G-code or sliced .3mf files exported from your slicer."
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        if let spool {
            Task { await importSlices(panel.urls, for: spool) }
        } else {
            openFiles(panel.urls)
        }
    }

    /// Opens the import window at its first step.
    func chooseSpreadsheet() {
        sheet = .importSpreadsheet(nil)
    }

    func pickSpreadsheet() -> URL? {
        let panel = NSOpenPanel()
        panel.message = "Choose your filament spreadsheet (.xlsx or .csv)."
        panel.allowedContentTypes = Self.spreadsheetExtensions.compactMap { UTType(filenameExtension: $0) }
        return panel.runModal() == .OK ? panel.url : nil
    }

    func saveImportTemplate(sample: Bool, excel: Bool) {
        let name = "SmartSpool \(sample ? "Example" : "Template").\(excel ? "xlsx" : "csv")"
        let type = excel ? UTType(filenameExtension: "xlsx") : .commaSeparatedText
        guard let url = save(name, type: type) else { return }
        write(excel ? ImportTemplates.xlsx(sample: sample) : ImportTemplates.csv(sample: sample), to: url)
    }

    /// Entry point for drag and drop, the Open panel and "Open With".
    func openFiles(_ urls: [URL]) {
        if let spreadsheet = urls.first(where: { Self.spreadsheetExtensions.contains($0.pathExtension.lowercased()) }) {
            sheet = .importSpreadsheet(spreadsheet)
            return
        }
        let slices = urls.filter(\.isFileURL)
        guard !slices.isEmpty else { return }
        Task { await importSlices(slices) }
    }

    /// `spool` is chosen in advance for files that use a single tool.
    func importSlices(_ urls: [URL], for spool: UUID? = nil) async {
        guard let store else { return }
        var problems: [String] = []
        var added: UUID?
        var duplicates: [String] = []
        var unassigned: [String] = []
        for url in urls {
            do {
                // Large files are read away from the main thread.
                let slice = try await Task.detached { try SliceReader.read(url: url) }.value
                let result = try await store.addJob(slice.job(source: .file))
                if let execution = result.execution {
                    added = execution.id
                    if let spool {
                        let used = result.job.metadata.tools.filter { ($0.grams ?? Grams(1)) > .zero }
                        // With several tools it would be a guess which one this spool feeds.
                        if used.count <= 1 {
                            try await store.assign(
                                [ToolAssignment(tool: used.first?.tool ?? 0, spoolID: spool)], to: execution.id)
                        } else {
                            unassigned.append(result.job.name)
                        }
                    }
                } else {
                    duplicates.append(result.job.name)
                }
            } catch {
                problems.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        await refresh()
        if let added {
            section = .jobs
            selectedExecutionID = added
        }
        if !duplicates.isEmpty {
            notice = "Already imported: \(duplicates.joined(separator: ", ")). To print it again, use Print Again in Print History."
        }
        if !unassigned.isEmpty {
            notice = "\(unassigned.joined(separator: ", ")) uses more than one tool, so choose the spool for each."
        }
        if !problems.isEmpty { alert = problems.joined(separator: "\n") }
    }

    /// Picks up jobs left by the slicer helper.
    func collectSlicerInbox() async {
        guard let store, !isDemo else { return }
        let inbox = paths.inbox
        let pending = await Task.detached { SlicerInbox.pending(in: inbox) }.value
        var names: [String] = []
        for item in pending {
            do {
                if try await store.addJob(item.slice.job(source: .slicerHook)).execution != nil {
                    names.append(item.slice.fileName)
                }
                try SlicerInbox.remove(item.url)
            } catch {
                alert = "A job from your slicer could not be added: \(error.localizedDescription)"
            }
        }
        guard !names.isEmpty else { return }
        await refresh()
        notice = "Added from your slicer: \(names.joined(separator: ", "))"
    }

    // MARK: - Export, backup, restore

    private func save(_ name: String, type: UTType?, message: String? = nil) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        if let type { panel.allowedContentTypes = [type] }
        if let message { panel.message = message }
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func write(_ data: Data, to url: URL) {
        do {
            try data.write(to: url, options: .atomic)
            notice = "Saved \(url.lastPathComponent)."
        } catch {
            alert = error.localizedDescription
        }
    }

    func exportInventory() {
        guard let url = save("SmartSpool Inventory.csv", type: .commaSeparatedText) else { return }
        // Byte-order mark so Excel reads accented names correctly.
        write(Data(("\u{FEFF}" + CSVExporter.inventory(snapshot)).utf8), to: url)
    }

    func exportLedger() {
        guard let url = save("SmartSpool History.csv", type: .commaSeparatedText) else { return }
        write(Data(("\u{FEFF}" + CSVExporter.ledger(snapshot)).utf8), to: url)
    }

    func exportEverything() {
        guard let url = save("SmartSpool Export.json", type: .json) else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            write(try encoder.encode(snapshot), to: url)
        } catch {
            alert = error.localizedDescription
        }
    }

    func backUpNow() {
        let name = "SmartSpool \(Date().formatted(.iso8601.year().month().day())).\(InventoryStore.backupExtension)"
        guard let url = save(name, type: nil, message: "Keep a copy on another disk or in cloud storage.") else { return }
        Task {
            if await perform({ try await $0.backup(to: url) }) { notice = "Backup saved to \(url.lastPathComponent)." }
        }
    }

    func chooseBackupToRestore() -> URL? {
        let panel = NSOpenPanel()
        panel.message = "Choose a SmartSpool backup."
        panel.directoryURL = paths.backups
        return panel.runModal() == .OK ? panel.url : nil
    }

    func restore(from url: URL) {
        let backups = paths.backups
        Task {
            if await perform({ try await $0.restore(from: url, safetyDirectory: backups) }) {
                selectedSpoolID = nil
                selectedExecutionID = nil
                notice = "Restored. Your previous data was saved in the backups folder first."
            }
        }
    }
}
