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
        /// Whether the chosen spool's last count already includes this print.
        var answer = CountAnswer()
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
            line.spoolID.map(needingAnswer.contains) == true && line.answer[line.spoolID] == nil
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
                    TextField("Filament used (g)", text: $line.grams).accessibilityLabel("Filament used (g)")
                    if let estimate = line.estimate {
                        LabeledContent("Slicer estimate", value: estimate.formatted)
                    }
                    Toggle("I measured this amount with a scale", isOn: $line.measured)
                    if let spoolID = line.spoolID, needingAnswer.contains(spoolID) {
                        CountQuestion(spoolID: spoolID, grams: line.grams, answer: $line.answer[spoolID])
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
                    coveredByWeighing: needingAnswer.contains(spoolID) ? line.answer[spoolID] : nil))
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
    /// Set when recording a print the printer reported.
    var report: PrinterSuggestion?
    var initialSpool: UUID?
    var outcome: ExecutionState = .completed
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var spoolID: UUID?
    @State private var grams = ""
    @State private var minutes = ""
    @State private var completed = true

    @State private var answer = CountAnswer()
    /// Fixed for this sheet, so submitting twice records one print.
    @State private var jobID = UUID()

    private var asksAboutCount: Bool {
        completed && spoolID.map(model.snapshot.spoolsNeedingCountAnswer(executionID: nil).contains) == true
    }

    /// A print that did not finish is added first; what it used is entered on the next screen.
    private var unfinished: Bool { report != nil && outcome != .completed }

    private var gramsTitle: String {
        unfinished ? "Filament the whole print needs (g, optional)" : "Filament used or expected (g)"
    }

    private var confirmTitle: String {
        if unfinished { return "Next: What Was Used…" }
        return completed ? "Record and Deduct" : "Add as Planned"
    }

    var body: some View {
        Form {
            Section("Record a print") {
                TextField("Name", text: $name, prompt: Text("e.g. Bracket, gift box")).accessibilityLabel("Name")
                SpoolPicker(title: "Spool", material: nil, selection: $spoolID)
                if asksAboutCount, let spoolID {
                    CountQuestion(spoolID: spoolID, grams: grams, answer: $answer[spoolID])
                }
                TextField(gramsTitle, text: $grams).accessibilityLabel(gramsTitle)
                TextField("Print time in minutes (optional)", text: $minutes).accessibilityLabel("Print time in minutes (optional)")
                if let report {
                    Text(
                        report.estimatedGrams == nil
                            ? "The printer gave no weight for this file. Enter what your slicer showed."
                            : "The weight is the printer's estimate. Change it if your slicer showed something else."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                }
                if !unfinished {
                    Toggle("Already finished successfully: deduct now", isOn: $completed)
                }
                Text("For several spools in one print, import the G-code instead.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheetButtons(
            confirm: confirmTitle,
            isDisabled: name.trimmingCharacters(in: .whitespaces).isEmpty
                || (!unfinished && (UserInput.number(grams) ?? 0) <= 0)
                || (asksAboutCount && answer[spoolID] == nil)
                || ((completed || unfinished) && spoolID == nil),
            cancel: { dismiss() }, action: record
        )
        .frame(width: 480)
        .onAppear(perform: prefill)
    }

    private func prefill() {
        if spoolID == nil { spoolID = initialSpool }
        guard let report else { return }
        name = report.fileName.map(PrintMatching.printName) ?? ""
        if let estimate = report.estimatedGrams {
            grams = estimate.formatted(.number.precision(.fractionLength(0...1)).grouping(.never))
        }
        completed = outcome == .completed
    }

    private func record() async {
        let value = UserInput.number(grams).flatMap { $0 > 0 ? $0 : nil }
        guard unfinished || value != nil else { return }
        let amount = Grams(value ?? 0)
        let spool = model.snapshot.spool(spoolID)
        let seconds = UserInput.number(minutes).map { Int(max(0, min($0, 1_000_000)) * 60) }
        var job = PrintJob(
            name: name.trimmingCharacters(in: .whitespaces),
            metadata: SliceMetadata(
                estimatedSeconds: seconds,
                tools: [
                    ToolUsage(
                        tool: 0, grams: value == nil ? nil : amount, material: spool?.material,
                        colorHex: spool?.colorHex)
                ]))
        job.id = jobID
        let entered = job
        let completed = completed
        let spoolID = spoolID
        let covered = asksAboutCount ? answer[spoolID] : nil
        let report = report
        if await model.perform({
            try await $0.recordPrint(
                entered, spoolID: spoolID, grams: amount, completed: completed, coveredByWeighing: covered,
                printerID: report?.printerID, printerJobID: report?.jobID)
        }) {
            let recorded = model.snapshot.executions.first { $0.jobID == entered.id }
            if let recorded, completed { model.printerMonitor.resolve(recorded, job: entered) }
            if let recorded, unfinished {
                model.sheet = .finish(recorded, outcome)
            } else {
                dismiss()
            }
        }
    }
}

/// Asked when a spool's count might already include the print. Deliberately has no default.
struct CountQuestion: View {
    let spoolID: UUID
    let grams: String
    @Binding var answer: Bool?
    @Environment(AppModel.self) private var model

    private var reason: String {
        guard let count = model.snapshot.latestCount(spoolID) else { return "" }
        let when = count.entry.date.formatted(date: .abbreviated, time: .shortened)
        let left = count.remaining.formatted
        let what =
            switch count.entry.kind {
            case .weighing: "You weighed this spool on \(when), and it had \(left) left."
            case .stockCount: "You set this spool to \(left) left on \(when)."
            default: "You added this spool on \(when) already part-used, with \(left) left."
            }
        return what + " If this print had already finished by then, its filament was already gone, "
            + "so it must not be subtracted again."
    }

    private var amount: String {
        UserInput.number(grams).map { Grams($0).formatted } ?? "the filament"
    }

    /// How the two choices name the moment the amount was last entered.
    private var moment: String {
        switch model.snapshot.latestCount(spoolID)?.entry.kind {
        case .weighing: "I weighed it"
        case .stockCount: "I set it"
        default: "I added it"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("When did this print finish?").font(.headline)
            Text(reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("When did this print finish?", selection: $answer) {
                Text("After \(moment): subtract \(amount)").tag(Bool?.some(false))
                Text("Before \(moment): subtract nothing").tag(Bool?.some(true))
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
        }
    }
}
