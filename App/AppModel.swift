import AppKit
import Observation
import SmartSpoolKit
import SwiftUI

enum SidebarItem: String, CaseIterable, Identifiable {
    case overview, library, jobs, history, printers, analytics, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .library: "Filament Library"
        case .jobs: "Print Jobs"
        case .history: "Print History"
        case .printers: "Printers"
        case .analytics: "Analytics"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.33percent"
        case .library: "circle.circle"
        case .jobs: "tray.full"
        case .history: "clock.arrow.circlepath"
        case .printers: "printer"
        case .analytics: "chart.bar.xaxis"
        case .settings: "gearshape"
        }
    }
}

enum AppSheet: Identifiable {
    case addSpool
    case editSpool(Spool)
    case duplicateSpool(Spool)
    case weigh(Spool)
    case adjust(Spool)
    /// The spool to start with, when the sheet is opened from one.
    case recordPrint(UUID?)
    case correctPrint(UUID, CorrectionMode)
    /// A print the printer reported that has no job yet.
    case recordReport(PrinterSuggestion, ExecutionState)
    case finish(PrintExecution, ExecutionState)
    case labels([Spool])
    /// `nil` asks for the file first.
    case importSpreadsheet(URL?)

    var id: String {
        switch self {
        case .addSpool: "add"
        case .editSpool(let spool): "edit-\(spool.id)"
        case .duplicateSpool(let spool): "duplicate-\(spool.id)"
        case .weigh(let spool): "weigh-\(spool.id)"
        case .adjust(let spool): "adjust-\(spool.id)"
        case .recordPrint(let spool): "record-\(spool?.uuidString ?? "")"
        case .correctPrint(let id, let mode): "correct-\(id)-\(mode.rawValue)"
        case .recordReport(let report, let outcome): "record-\(report.id)-\(outcome.rawValue)"
        case .finish(let execution, let state): "finish-\(execution.id)-\(state.rawValue)"
        case .labels: "labels"
        case .importSpreadsheet(let url): "import-\(url?.path ?? "")"
        }
    }
}

struct AppPaths {
    let root: URL
    var database: URL { root.appendingPathComponent("SmartSpool.sqlite") }
    var backups: URL { root.appendingPathComponent("Backups", isDirectory: true) }
    var inbox: URL { root.appendingPathComponent("Inbox", isDirectory: true) }

    static func standard() -> AppPaths {
        // The override exists for UI tests, which must never touch real inventory.
        if let override = ProcessInfo.processInfo.environment["SMARTSPOOL_DATA_DIR"] {
            return AppPaths(root: URL(fileURLWithPath: override, isDirectory: true))
        }
        // Unit tests run inside the real app, which must not open the real inventory.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return AppPaths(
                root: FileManager.default.temporaryDirectory.appendingPathComponent("SmartSpool-app-tests-\(UUID())"))
        }
        return AppPaths(root: URL.applicationSupportDirectory.appendingPathComponent("SmartSpool", isDirectory: true))
    }
}

@MainActor @Observable
final class AppModel {
    private(set) var snapshot = LibrarySnapshot()
    private(set) var isReady = false
    /// Set when the database cannot be opened; the app then offers no editing.
    private(set) var fatalMessage: String?
    /// Why, when the files themselves are the problem: it decides what can be offered.
    private(set) var health = DatabaseHealth.fine

    var section: SidebarItem = .overview
    var selectedSpoolIDs: Set<UUID> = []
    /// The one selected spool; `nil` when none or several are.
    var selectedSpoolID: UUID? {
        get { selectedSpoolIDs.count == 1 ? selectedSpoolIDs.first : nil }
        set { selectedSpoolIDs = newValue.map { [$0] } ?? [] }
    }
    /// Print History shows only this spool's prints.
    var historySpoolID: UUID?
    var selectedExecutionID: UUID?
    var sheet: AppSheet?
    var alert: String?
    /// Sheets that currently show their own error alert.
    var openSheets = 0
    var notice: String?

    let paths: AppPaths
    let isDemo: Bool
    private(set) var windowSize: CGSize?
    /// Demo-only: "--show=add|inspector|finish|labels" opens that view for screenshots.
    private var showcase: String?
    private(set) var store: InventoryStore?
    let printerMonitor = PrinterMonitor()
    private var inboxWatcher: InboxWatcher?
    private var pollTask: Task<Void, Never>?

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        isDemo = arguments.contains("--demo")
        paths = .standard()
        // "--screen=library" and "--appearance=light" support repeatable screenshots. The "=" matters:
        // AppKit treats a bare trailing word as a file to open, and then shows no window.
        func value(after flag: String) -> String? {
            arguments.first { $0.hasPrefix(flag + "=") }.map { String($0.dropFirst(flag.count + 1)) }
        }
        if let screen = value(after: "--screen").flatMap(SidebarItem.init) { section = screen }
        if let size = value(after: "--window")?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
            windowSize = CGSize(width: size[0], height: size[1])
        }
        showcase = value(after: "--show")
        if let appearance = value(after: "--appearance") {
            NSApplication.shared.appearance = NSAppearance(named: appearance == "light" ? .aqua : .darkAqua)
        }
    }

    func start() async {
        if let starting {
            await starting.value
            return
        }
        let task = Task { await open() }
        starting = task
        await task.value
    }

    private var starting: Task<Void, Never>?

    /// Offered when the inventory will not open. The unreadable files are kept beside the new one.
    func recoverFromBackup() {
        guard let backup = chooseBackupToRestore() else { return }
        let confirm = NSAlert()
        confirm.messageText = "Replace the inventory with this backup?"
        confirm.informativeText =
            "Anything recorded after “\(backup.lastPathComponent)” was made will not be in it. The current files are kept beside it."
        confirm.addButton(withTitle: "Cancel")
        confirm.addButton(withTitle: "Replace with Backup")
        guard confirm.runModal() == .alertSecondButtonReturn else { return }
        store = nil
        Task {
            do {
                try await InventoryStore.recover(databaseAt: paths.database, from: backup)
                fatalMessage = nil
                starting = nil
                await start()
            } catch {
                fatalMessage = error.localizedDescription
            }
        }
    }

    /// For an inventory that has disappeared when the user does not want a backup back.
    func startEmpty() {
        do {
            try InventoryStore.setAside(databaseAt: paths.database)
            fatalMessage = nil
            health = .fine
            starting = Task { await open(inspecting: false) }
        } catch {
            fatalMessage = error.localizedDescription
        }
    }

    /// For a damaged file that can still be read, so that nothing readable is locked away.
    func openAnyway() {
        fatalMessage = nil
        starting = Task {
            await open(inspecting: false)
            if isReady {
                alert =
                    "This inventory is damaged. Export it now with Settings ▸ Export Everything, then restore a backup. "
                    + "No automatic backup is made while it is damaged."
            }
        }
    }

    private func open(inspecting: Bool = true) async {
        if !isDemo && inspecting {
            health = await InventoryStore.inspect(databaseAt: paths.database, backups: paths.backups)
            fatalMessage =
                switch health {
                case .fine: nil
                case .damaged: "The inventory file is damaged."
                case .missing: "The inventory file is missing, but SmartSpool has been used on this Mac before."
                case .newer: "It was saved by a newer version of SmartSpool. Update the app to open it."
                case .upgradeFailed:
                    "It could not be upgraded for this version. Check that the disk has free space, "
                        + "or install the version of SmartSpool you had before to keep using it."
                }
            if fatalMessage != nil { return }
        }
        do {
            let store = try InventoryStore(url: isDemo ? nil : paths.database)
            self.store = store
            if isDemo { try await DemoData.load(into: store) }
            snapshot = try await store.snapshot()
            isReady = true
            if isDemo { present(showcase) }
        } catch {
            fatalMessage = error.localizedDescription
            return
        }
        guard !isDemo else { return }
        if health != .damaged {
            do {
                try await store?.automaticBackup(in: paths.backups)
            } catch {
                alert = "Today's automatic backup failed: \(error.localizedDescription)"
            }
        }
        await collectSlicerInbox()
        inboxWatcher = InboxWatcher(directory: paths.inbox) { [weak self] in
            Task { await self?.collectSlicerInbox() }
        }
        printerMonitor.load(from: paths.root.appendingPathComponent("printer-monitor.json"))
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.printerMonitor.poll(self.snapshot.printers)
                // At most one a day; covers an app that is left open for weeks.
                if self.health != .damaged {
                    _ = try? await self.store?.automaticBackup(in: self.paths.backups)
                }
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private func present(_ showcase: String?) {
        let low = snapshot.lowStockSpools.first ?? snapshot.spools.first
        switch showcase {
        case "add": sheet = .addSpool
        case "inspector": selectedSpoolID = low?.id
        case "labels": sheet = .labels(snapshot.visibleSpools)
        case "finish":
            if let execution = snapshot.executions.first(where: { !$0.state.isFinished }) {
                sheet = .finish(execution, .completed)
            }
        default: break
        }
    }

    func refresh() async {
        guard let store else { return }
        do {
            snapshot = try await store.snapshot()
        } catch {
            alert = error.localizedDescription
        }
    }

    /// Runs a change, reloads, and reports any failure. Returns whether it succeeded.
    @discardableResult
    func perform(_ change: @escaping @Sendable (InventoryStore) async throws -> Void) async -> Bool {
        guard let store else { return false }
        do {
            try await change(store)
            await refresh()
            return true
        } catch {
            await refresh()
            alert = error.localizedDescription
            return false
        }
    }

    func run(_ change: @escaping @Sendable (InventoryStore) async throws -> Void) {
        Task { await perform(change) }
    }

    func show(spool id: UUID) {
        section = .library
        selectedSpoolID = id
    }

    func showHistory(of spool: UUID) {
        historySpoolID = spool
        selectedExecutionID = nil
        section = .history
    }

    func setArchived(_ archived: Bool, spools: [UUID]) {
        run { store in
            for id in spools { try await store.setArchived(archived, spoolID: id) }
        }
    }

    func show(execution id: UUID) {
        let finished = snapshot.executions.first { $0.id == id }?.state.isFinished ?? false
        section = finished ? .history : .jobs
        selectedExecutionID = id
    }

    /// Finds a spool by its label code, identifier or `smartspool://` link.
    func spool(matching text: String) -> Spool? {
        var key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: key), url.scheme?.lowercased() == "smartspool" {
            key = url.lastPathComponent
        }
        return snapshot.visibleSpools.first {
            $0.code.caseInsensitiveCompare(key) == .orderedSame || $0.id.uuidString.caseInsensitiveCompare(key) == .orderedSame
        }
    }

    func open(_ url: URL) {
        if url.isFileURL {
            openFiles([url])
        } else if let spool = spool(matching: url.absoluteString) {
            show(spool: spool.id)
        } else {
            alert = "No spool matches that link."
        }
    }
}
