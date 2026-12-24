import SmartSpoolKit
import SwiftUI

/// Confirms what a print actually used. This is the only place print consumption is deducted.
struct FinishSheet: View {
    private struct Line: Identifiable {
        let id: Int
        var estimate: Grams?
        var material: String?
        var spoolID: UUID?
        var grams: String
        var measured: Bool
        /// The user's answer to "was the spool weighed after this print?"
        var covered: Bool?
    }

    let execution: PrintExecution
    let outcome: ExecutionState
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var lines: [Line] = []
    @State private var note = ""
    @State private var problem: String?

    private var title: String {
        switch outcome {
        case .completed: "Record completed print"
        case .failed: "Record failed print"
        default: "Record canceled print"
        }
    }

    private var needingAnswer: Set<UUID> {
        model.snapshot.spoolsNeedingCountAnswer(executionID: execution.id)
    }

    private var isUnanswered: Bool {
        lines.contains { line in
            line.spoolID.map(needingAnswer.contains) == true && line.covered == nil
        }
    }

    var body: some View {
        Form {
            Section(title) {
                Text(model.snapshot.job(execution.jobID)?.name ?? "")
                Text(
                    outcome == .completed
                        ? "Check the amounts. They come from the slicer unless you change them."
                        : "Enter what was actually used. Leave 0 if nothing was extruded."
                )
                .font(.callout).foregroundStyle(.secondary)
            }
            ForEach($lines) { $line in
                Section("Tool \(line.id + 1)") {
                    SpoolPicker(title: "Spool", material: line.material, selection: $line.spoolID)
                        .onChange(of: line.spoolID) { line.covered = nil }
                    TextField("Filament used (g)", text: $line.grams).accessibilityLabel("Filament used (g)")
                    if let estimate = line.estimate {
                        LabeledContent("Slicer estimate", value: estimate.formatted)
                    }
                    Toggle("I measured this amount with a scale", isOn: $line.measured)
                    if let spoolID = line.spoolID, needingAnswer.contains(spoolID) {
                        CountQuestion(answer: $line.covered)
                    }
                }
            }
            Section {
                TextField("Note", text: $note).accessibilityLabel("Note")
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .sheetButtons(confirm: "Record and Deduct", isDisabled: isUnanswered, cancel: { dismiss() }, action: record)
        .frame(width: 500, height: 520)
        .onAppear(perform: load)
    }

    private func load() {
        var tools = model.snapshot.job(execution.jobID)?.metadata.tools.filter { ($0.grams ?? Grams(1)) > .zero } ?? []
        if tools.isEmpty { tools = [ToolUsage(tool: 0)] }
        lines = tools.map { usage in
            Line(
                id: usage.tool, estimate: usage.grams, material: usage.material,
                spoolID: execution.spoolID(forTool: usage.tool),
                grams: outcome == .completed ? UserInput.text(usage.grams) : "0", measured: false)
        }
    }

    private func record() async {
        problem = nil
        var consumption: [Consumption] = []
        for line in lines {
            guard let value = UserInput.number(line.grams), value >= 0 else {
                problem = "Enter the grams used by tool \(line.id + 1) (0 if none)."
                return
            }
            let grams = Grams(value)
            guard let spoolID = line.spoolID else {
                if grams == .zero && outcome != .completed { continue }
                problem = "Choose the spool used by tool \(line.id + 1)."
                return
            }
            if outcome == .completed && grams == .zero && line.estimate == nil {
                problem = "The file had no estimate, so enter how much was used."
                return
            }
            let basis: Basis = line.measured ? .measured : grams == line.estimate ? .estimated : .declared
            consumption.append(
                Consumption(
                    tool: line.id, spoolID: spoolID, grams: grams, basis: basis,
                    coveredByWeighing: needingAnswer.contains(spoolID) ? line.covered : nil))
        }
        let id = execution.id
        let outcome = outcome
        let note = note
        let used = consumption
        if await model.perform({ try await $0.finish(id, as: outcome, consumption: used, note: note) }) {
            model.printerMonitor.resolve(execution, job: model.snapshot.job(execution.jobID))
            model.selectedExecutionID = nil
            dismiss()
        }
    }
}

struct RecordPrintSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var spoolID: UUID?
    @State private var grams = ""
    @State private var minutes = ""
    @State private var completed = true

    @State private var covered: Bool?
    /// Fixed for this sheet, so submitting twice records one print.
    @State private var jobID = UUID()

    private var asksAboutCount: Bool {
        completed && spoolID.map(model.snapshot.spoolsNeedingCountAnswer(executionID: nil).contains) == true
    }

    var body: some View {
        Form {
            Section("Record a print") {
                TextField("Name", text: $name, prompt: Text("Bracket, gift box…")).accessibilityLabel("Name")
                SpoolPicker(title: "Spool", material: nil, selection: $spoolID)
                    .onChange(of: spoolID) { covered = nil }
                if asksAboutCount {
                    CountQuestion(answer: $covered)
                }
                TextField("Filament used or expected (g)", text: $grams).accessibilityLabel("Filament used or expected (g)")
                TextField("Print time in minutes (optional)", text: $minutes).accessibilityLabel("Print time in minutes (optional)")
                Toggle("Already finished successfully: deduct now", isOn: $completed)
                Text("For several spools in one print, import the G-code instead.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheetButtons(
            confirm: completed ? "Record and Deduct" : "Add as Planned",
            isDisabled: name.trimmingCharacters(in: .whitespaces).isEmpty || (UserInput.number(grams) ?? 0) <= 0
                || (completed && spoolID == nil),
            cancel: { dismiss() }, action: record
        )
        .frame(width: 480)
    }

    private func record() async {
        guard let value = UserInput.number(grams) else { return }
        let amount = Grams(value)
        let spool = model.snapshot.spool(spoolID)
        let seconds = UserInput.number(minutes).map { Int(max(0, min($0, 1_000_000)) * 60) }
        var job = PrintJob(
            name: name.trimmingCharacters(in: .whitespaces),
            metadata: SliceMetadata(
                estimatedSeconds: seconds,
                tools: [ToolUsage(tool: 0, grams: amount, material: spool?.material, colorHex: spool?.colorHex)]))
        job.id = jobID
        let entered = job
        let completed = completed
        let spoolID = spoolID
        let covered = asksAboutCount ? covered : nil
        if await model.perform({
            try await $0.recordPrint(
                entered, spoolID: spoolID, grams: amount, completed: completed, coveredByWeighing: covered)
        }) {
            dismiss()
        }
    }
}

/// Asked when a spool's count might already include the print. Deliberately has no default.
struct CountQuestion: View {
    @Binding var answer: Bool?

    var body: some View {
        Picker("Was this spool last weighed or set after this print?", selection: $answer) {
            Text("Choose…").tag(Bool?.none)
            Text("No: deduct the filament").tag(Bool?.some(false))
            Text("Yes: it is already included").tag(Bool?.some(true))
        }
    }
}
