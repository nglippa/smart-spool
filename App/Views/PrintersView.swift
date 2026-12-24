import SmartSpoolKit
import SwiftUI

struct PrintersView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: Printer?
    @State private var removing: Printer?

    var body: some View {
        let printers = model.snapshot.printers
        Group {
            if printers.isEmpty {
                ContentUnavailableView {
                    Label("No printers", systemImage: "printer")
                } description: {
                    Text("Printers are optional. Add a Prusa printer with PrusaLink to see its status here.\nSmartSpool only reads status and never controls the printer.")
                } actions: {
                    Button("Add Printer…") { editing = Printer() }.buttonStyle(.borderedProminent)
                }
            } else {
                List {
                    if !model.printerMonitor.suggestions.isEmpty {
                        Section("Waiting for you") {
                            ForEach(model.printerMonitor.suggestions.reversed()) { SuggestionRow(suggestion: $0) }
                        }
                    }
                    Section("Printers") {
                        ForEach(printers) { printer in
                            row(printer)
                                .contextMenu {
                                    Button("Edit…") { editing = printer }
                                    Button("Remove…", role: .destructive) { removing = printer }
                                }
                        }
                    }
                }
            }
        }
        .navigationTitle("Printers")
        .toolbar {
            Button("Add Printer", systemImage: "plus") { editing = Printer() }
            Button("Check Now", systemImage: "arrow.clockwise") {
                Task { await model.printerMonitor.poll(printers) }
            }
            .disabled(printers.isEmpty)
        }
        .sheet(item: $editing) { PrinterEditor(printer: $0).environment(model) }
        .confirmationDialog(
            "Remove this printer?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { printer in
            Button("Remove \(printer.name)", role: .destructive) {
                let id = printer.id
                model.printerMonitor.forget(id)
                try? Keychain.removeSecret(for: id)
                model.run { try await $0.deletePrinter(id) }
            }
        } message: { _ in
            Text("Its saved password is removed from the Keychain. Print history is kept.")
        }
    }

    private func row(_ printer: Printer) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(printer.name).font(.headline)
                Text([printer.model, printer.host].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                switch model.printerMonitor.readings[printer.id] {
                case .online(let status):
                    Text(description(status))
                    if let progress = status.progress, status.state == .printing || status.state == .paused {
                        ProgressView(value: min(max(progress, 0), 1)).frame(maxWidth: 260)
                            .accessibilityLabel("Print progress")
                    }
                case .offline(let message):
                    Label(message, systemImage: "wifi.slash").foregroundStyle(.secondary)
                case .checking, nil:
                    Text("Checking…").foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Edit…") { editing = printer }
        }
        .padding(.vertical, 4)
    }

    private func description(_ status: PrinterStatus) -> String {
        var parts = [status.state.title]
        if let name = status.fileName { parts.append(name) }
        if let progress = status.progress { parts.append(progress.formatted(.percent.precision(.fractionLength(0)))) }
        if let left = status.timeRemaining { parts.append("\(durationText(left)) left") }
        return parts.joined(separator: " · ")
    }
}

/// Turns a printer report into an action the user confirms.
struct SuggestionRow: View {
    let suggestion: PrinterSuggestion
    @Environment(AppModel.self) private var model

    private var open: [PrintExecution] { model.snapshot.executions.filter { !$0.state.isFinished } }

    /// The one open print this report clearly refers to, or nil when it is uncertain.
    private var match: PrintExecution? {
        if let linked = open.first(where: {
            $0.printerID == suggestion.printerID && $0.printerJobID == suggestion.jobID
        }) {
            return linked
        }
        guard let name = suggestion.fileName.map(stem) else { return nil }
        let candidates = open.filter { execution in
            guard execution.printerJobID == nil, let job = model.snapshot.job(execution.jobID) else { return false }
            return stem(job.name) == name || job.fileName.map(stem) == name
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    private func stem(_ name: String) -> String {
        var result = name.lowercased()
        for suffix in [".bgcode", ".gcode", ".gco"] where result.hasSuffix(suffix) {
            result.removeLast(suffix.count)
        }
        return result
    }

    private var message: String {
        let printer = model.snapshot.printers.first { $0.id == suggestion.printerID }?.name ?? "Printer"
        let file = suggestion.fileName ?? "a print"
        return switch suggestion.kind {
        case .started: "\(printer) started \(file)."
        case .finished: "\(printer) reports \(file) finished. Check the part, then confirm."
        case .stopped: "\(printer) reports \(file) was stopped. Record what was used."
        case .failed: "\(printer) reported an error during \(file)."
        case .ambiguous: "\(printer) is no longer printing \(file), but how it ended is unknown."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(message)
            Text(suggestion.date.formatted(date: .abbreviated, time: .shortened))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if let match {
                    actions(match)
                } else {
                    Text("No single matching print job.").font(.caption).foregroundStyle(.secondary)
                    Button("Open Print Jobs") { model.section = .jobs }
                }
                Button("Dismiss") { model.printerMonitor.dismiss(suggestion) }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func actions(_ execution: PrintExecution) -> some View {
        switch suggestion.kind {
        case .started:
            Button("Mark as Printing") {
                let id = execution.id
                let printer = suggestion.printerID
                let jobID = suggestion.jobID
                let item = suggestion
                Task {
                    if await model.perform({
                        try await $0.setState(.printing, of: id, printerID: printer, printerJobID: jobID)
                    }) {
                        model.printerMonitor.dismiss(item)
                    }
                }
            }
        case .finished:
            Button("Confirm Completed…") { model.sheet = .finish(execution, .completed) }
        case .stopped:
            Button("Record Cancellation…") { model.sheet = .finish(execution, .canceled) }
        case .failed:
            Button("Record Failure…") { model.sheet = .finish(execution, .failed) }
        case .ambiguous:
            Button("It Completed…") { model.sheet = .finish(execution, .completed) }
            Button("It Failed…") { model.sheet = .finish(execution, .failed) }
        }
    }
}

struct PrinterEditor: View {
    @State var printer: Printer
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var secret = ""
    @State private var result: (ok: Bool, message: String)?
    @State private var testing = false

    private var isNew: Bool { !model.snapshot.printers.contains { $0.id == printer.id } }

    var body: some View {
        Form {
            Section(isNew ? "Add Printer" : "Edit Printer") {
                TextField("Name", text: $printer.name, prompt: Text("MK4S in the office")).accessibilityLabel("Name")
                TextField("Address", text: $printer.host, prompt: Text("192.168.1.50 or printer.local")).accessibilityLabel("Address")
                TextField("Model (optional)", text: $printer.model).accessibilityLabel("Model (optional)")
                Picker("Sign in with", selection: $printer.authentication) {
                    Text("PrusaLink user and password").tag(PrinterAuthentication.password)
                    Text("API key").tag(PrinterAuthentication.apiKey)
                }
                if printer.authentication == .password {
                    TextField("User", text: $printer.username).accessibilityLabel("User")
                }
                SecureField(printer.authentication == .password ? "Password" : "API key", text: $secret).accessibilityLabel(printer.authentication == .password ? "Password" : "API key")
                Text("On the printer: Settings → Network → PrusaLink. The password is kept in your Mac's Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Button("Test Connection", action: test).disabled(testing || printer.host.isEmpty)
                    if testing { ProgressView().controlSize(.small) }
                }
                if let result {
                    Label(result.message, systemImage: result.ok ? "checkmark.circle" : "xmark.octagon")
                }
            }
        }
        .formStyle(.grouped)
        .sheetButtons(
            confirm: "Save",
            isDisabled: printer.name.trimmingCharacters(in: .whitespaces).isEmpty || printer.host.isEmpty,
            cancel: { dismiss() }, action: save
        )
        .frame(width: 480, height: 460)
        .onAppear { secret = (try? Keychain.secret(for: printer.id)) ?? "" }
    }

    private func test() {
        testing = true
        result = nil
        let printer = printer
        let secret = secret
        Task {
            defer { testing = false }
            do {
                let info = try await PrusaLinkClient(printer: printer, secret: secret).info()
                result = (true, "Connected." + (info.firmware.map { " Firmware \($0)." } ?? ""))
            } catch {
                result = (false, error.localizedDescription)
            }
        }
    }

    private func save() {
        do {
            _ = try PrusaLinkClient(printer: printer, secret: secret)
            try Keychain.setSecret(secret, for: printer.id)
        } catch {
            result = (false, error.localizedDescription)
            return
        }
        model.printerMonitor.secretChanged(printer.id)
        let printer = printer
        Task {
            if await model.perform({ try await $0.save(printer) }) {
                await model.printerMonitor.poll(model.snapshot.printers)
                dismiss()
            }
        }
    }
}
