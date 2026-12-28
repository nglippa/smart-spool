import SmartSpoolKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppUpdater.self) private var updater
    @State private var threshold = ""
    @State private var currency = ""
    @State private var integrationEnabled = true
    @State private var restoring: URL?
    @State private var undoing: ImportBatch?

    private var helper: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/smartspool-hook") }

    /// Quoted for the slicer, which hands the line to a shell.
    private var command: String {
        "\"" + helper.path.reduce(into: "") { result, character in
            if "\\\"$`".contains(character) { result.append("\\") }
            result.append(character)
        } + "\""
    }

    var body: some View {
        Form {
            Section("General") {
                TextField("Warn when a spool has less than (g)", text: $threshold).accessibilityLabel("Warn when a spool has less than (g)").onSubmit(saveGeneral)
                TextField("Currency for new spools", text: $currency).accessibilityLabel("Currency for new spools").onSubmit(saveGeneral)
                Button("Apply", action: saveGeneral)
                    .disabled(
                        UserInput.number(threshold).map { Grams($0) } == model.snapshot.settings.lowStockThreshold
                            && currency == model.snapshot.settings.currency)
            }
            slicer
            backups
            Section("Spreadsheets and export") {
                HStack {
                    Button("Import Spreadsheet…") { model.chooseSpreadsheet() }
                    Button("Export Inventory (CSV)…") { model.exportInventory() }
                    Button("Export History (CSV)…") { model.exportLedger() }
                }
                Button("Export Everything (JSON)…") { model.exportEverything() }
                ForEach(model.snapshot.importBatches.reversed()) { batch in
                    LabeledContent {
                        if batch.rolledBackAt == nil {
                            Button("Undo…") { undoing = batch }
                        } else {
                            Text("Undone").foregroundStyle(.secondary)
                        }
                    } label: {
                        Text(batch.fileName)
                        Text("\(batch.spoolCount) spools, \(batch.date.formatted(date: .abbreviated, time: .shortened))")
                    }
                }
            }
            Section("Updates") {
                Toggle(
                    "Check for updates automatically",
                    isOn: Binding(get: { updater.automaticallyChecks }, set: { updater.setAutomaticallyChecks($0) })
                )
                .disabled(!updater.isRunning)
                .accessibilityIdentifier("settings.automaticUpdates")
            }
            Section("About") {
                LabeledContent("SmartSpool", value: version)
                Text("Every spool. Every print. Every gram. By Lippa Labs.")
                Text("No account, analytics or cloud. Update checks download from GitHub. Uses Apple system frameworks, SQLite (public domain) and Sparkle (MIT license).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .onAppear {
            threshold = UserInput.text(model.snapshot.settings.lowStockThreshold)
            currency = model.snapshot.settings.currency
            integrationEnabled = SlicerInbox.isEnabled(root: model.paths.root)
        }
        .onChange(of: model.snapshot.settings) { _, settings in
            threshold = UserInput.text(settings.lowStockThreshold)
            currency = settings.currency
        }
        .confirmationDialog(
            "Replace all data with this backup?",
            isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }), presenting: restoring
        ) { url in
            Button("Restore \(url.lastPathComponent)", role: .destructive) { model.restore(from: url) }
        } message: { _ in
            Text("The current data is backed up first, so you can go back.")
        }
        .confirmationDialog(
            "Undo this import?", isPresented: Binding(get: { undoing != nil }, set: { if !$0 { undoing = nil } }),
            presenting: undoing
        ) { batch in
            Button("Remove Imported Spools", role: .destructive) {
                let id = batch.id
                Task {
                    var kept = 0
                    guard let store = model.store else { return }
                    do {
                        kept = try await store.rollbackImport(id).count
                    } catch {
                        model.alert = error.localizedDescription
                    }
                    await model.refresh()
                    if kept > 0 { model.alert = "\(kept) spool(s) were kept because they have been used since the import." }
                }
            }
        } message: { _ in
            Text("Spools from this import that have not been used are removed from inventory.")
        }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] ?? "dev") (\(info?["CFBundleVersion"] ?? "0"))"
    }

    private var slicer: some View {
        Section("Slicer") {
            Toggle("Receive jobs from my slicer", isOn: $integrationEnabled)
                .onChange(of: integrationEnabled) { _, enabled in
                    do {
                        try SlicerInbox.setEnabled(enabled, root: model.paths.root)
                    } catch {
                        model.alert = error.localizedDescription
                    }
                }
            Text("**PrusaSlicer:** switch to Expert mode, open Print Settings → Output options → Post-processing scripts, paste the line below and save the print profile. Export or upload as usual.")
                .fixedSize(horizontal: false, vertical: true)
            Text("**Orca-Flashforge:** turn on Advanced, open Process → Others → Post-processing Scripts, paste the line and save the profile. It runs only when you use File → Export → Export G-code, or “Export G-code file” beside the Print button. After Print or Send, record the print from the Printers screen instead.")
                .fixedSize(horizontal: false, vertical: true)
            LabeledContent("Line to paste") {
                HStack {
                    Text(command).font(.callout.monospaced()).textSelection(.enabled).lineLimit(2)
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                    }
                }
            }
            if !helper.path.hasPrefix("/Applications/") {
                Label("Move SmartSpool to the Applications folder before copying this line.", systemImage: "exclamationmark.triangle")
            }
            if !FileManager.default.isExecutableFile(atPath: helper.path) {
                Label("The helper is missing from this copy of the app.", systemImage: "xmark.octagon")
            }
            Text("Repeat for each profile you use. To remove it, delete the line and save the profile. Do that before deleting SmartSpool, or the slicer will report a missing script. The helper only reads the G-code.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var backups: some View {
        Section("Backup") {
            HStack {
                Button("Back Up Now…") { model.backUpNow() }
                Button("Restore…") { restoring = model.chooseBackupToRestore() }
                Button("Show Automatic Backups") {
                    try? FileManager.default.createDirectory(at: model.paths.backups, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(model.paths.backups)
                }
            }
            .disabled(model.isDemo)
            Text("SmartSpool backs up once a day when opened and keeps the last 30. Your data lives in \(model.paths.root.path).")
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private func saveGeneral() {
        guard let value = UserInput.number(threshold), value >= 0 else {
            model.alert = "Enter the warning level in grams."
            return
        }
        let code = currency.trimmingCharacters(in: .whitespaces).uppercased()
        guard code.count == 3 else {
            model.alert = "Enter a three-letter currency code, such as USD."
            return
        }
        currency = code
        let settings = AppSettings(lowStockThreshold: Grams(value), currency: code)
        model.run { try await $0.save(settings) }
    }
}
