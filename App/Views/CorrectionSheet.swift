import SmartSpoolKit
import SwiftUI

enum CorrectionMode: String {
    case edit, delete, restore
}

/// Edits, deletes or restores a finished print, showing what it does to the spools before it is done.
struct CorrectionSheet: View {
    private struct Line: Identifiable {
        let id: Int
        var material: String?
        var spoolID: UUID?
        var grams: String
        var measured: Bool
        /// As recorded, so that untouched text keeps the exact amount and basis.
        var original: (grams: Grams, text: String, basis: Basis)
    }

    let executionID: UUID
    let mode: CorrectionMode
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var outcome = ExecutionState.completed
    @State private var finishedAt = Date()
    @State private var minutes = ""
    @State private var originalMinutes: (seconds: Int?, text: String) = (nil, "")
    @State private var note = ""
    @State private var lines: [Line] = []
    @State private var answers: [UUID: Bool] = [:]
    @State private var preview: CorrectionPreview?
    /// Spools whose last count might already include this print.
    @State private var questions: [UUID] = []
    @State private var problem: String?
    @State private var accepted = false
    @State private var loaded = false

    private var execution: PrintExecution? {
        (model.snapshot.executions + model.snapshot.deletedExecutions).first { $0.id == executionID }
    }

    private var title: String {
        switch mode {
        case .edit: "Edit print"
        case .delete: "Delete print"
        case .restore: "Restore print"
        }
    }

    /// The change as entered, or why it cannot be made yet.
    private func change(answering: Bool) -> Result<PrintChange, InventoryError> {
        switch mode {
        case .delete: return .success(.delete)
        case .restore: return .success(.restore)
        case .edit: break
        }
        var uses: [Consumption] = []
        for line in lines {
            guard let value = UserInput.number(line.grams), value >= 0 else {
                return .failure(.invalid("Enter the grams used by tool \(line.id + 1) (0 if none)."))
            }
            let untouched = line.grams == line.original.text
            let grams = untouched ? line.original.grams : Grams(value)
            guard let spoolID = line.spoolID else {
                if grams == .zero { continue }
                return .failure(.invalid("Choose the spool used by tool \(line.id + 1)."))
            }
            let basis = Basis.forEditedAmount(
                measuredTicked: line.measured, untouched: untouched, recorded: line.original.basis)
            uses.append(
                Consumption(
                    tool: line.id, spoolID: spoolID, grams: grams, basis: basis,
                    coveredByWeighing: answering ? answers[spoolID] : nil))
        }
        var seconds = originalMinutes.seconds
        if minutes != originalMinutes.text {
            if minutes.trimmingCharacters(in: .whitespaces).isEmpty {
                seconds = nil
            } else if let value = UserInput.number(minutes), value >= 0 {
                seconds = Int(min(value, 1_000_000) * 60)
            } else {
                return .failure(.invalid("Enter the print time in minutes, or leave it empty."))
            }
        }
        return .success(
            .edit(
                PrintRevision(
                    name: name, outcome: outcome, finishedAt: finishedAt, seconds: seconds, note: note, uses: uses)))
    }

    private var unanswered: Bool { questions.contains { answers[$0] == nil } }

    private var changesNothing: Bool { mode == .edit && preview?.changesNothing == true }

    private var canApply: Bool {
        guard let preview, problem == nil, !unanswered, !changesNothing else { return false }
        return preview.cautions.isEmpty || accepted
    }

    private var confirmTitle: String {
        switch mode {
        case .edit: "Save Changes"
        case .delete: "Delete Print"
        case .restore: "Restore Print"
        }
    }

    var body: some View {
        Form {
            Section(title) {
                if mode == .edit {
                    TextField("Name", text: $name).accessibilityLabel("Name")
                    Picker("Outcome", selection: $outcome) {
                        ForEach([ExecutionState.completed, .failed, .canceled], id: \.self) { Text($0.title).tag($0) }
                    }
                    DatePicker("Finished", selection: $finishedAt)
                    TextField("Print time in minutes (optional)", text: $minutes)
                        .accessibilityLabel("Print time in minutes (optional)")
                    TextField("Note", text: $note).accessibilityLabel("Note")
                } else if let execution {
                    Text(model.snapshot.name(of: execution)).font(.headline)
                    Text(
                        mode == .delete
                            ? "The print leaves your history and its filament goes back where that is still right. You can restore it from Print History ▸ Deleted."
                            : "The print returns to your history and its filament is taken off again where that is still right."
                    )
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if mode == .edit {
                ForEach($lines) { $line in
                    Section("Tool \(line.id + 1)") {
                        SpoolPicker(title: "Spool", material: line.material, selection: $line.spoolID)
                        TextField("Filament used (g)", text: $line.grams).accessibilityLabel("Filament used (g)")
                        Toggle("I measured this amount with a scale", isOn: $line.measured)
                        if let spoolID = line.spoolID, questions.contains(spoolID),
                            lines.first(where: { $0.spoolID == spoolID })?.id == line.id
                        {
                            CountQuestion(spoolID: spoolID, grams: line.grams, answer: $answers[spoolID])
                        }
                    }
                }
            }
            changes
        }
        .formStyle(.grouped)
        .sheetButtons(confirm: confirmTitle, isDisabled: !canApply, cancel: { dismiss() }, action: apply)
        .frame(width: 520, height: mode == .edit ? 640 : 460)
        .onAppear(perform: load)
        // Answers and the tick were about the inventory as it then stood.
        .onChange(of: model.snapshot.ledger.count) {
            answers = [:]
            accepted = false
        }
        .task(id: PreviewKey(change: change(answering: true), ledger: model.snapshot.ledger.count, loaded: loaded)) {
            await refreshPreview()
        }
    }

    private struct PreviewKey: Equatable {
        var change: Result<PrintChange, InventoryError>
        var ledger: Int
        var loaded: Bool
    }

    private var changes: some View {
        Section("Changes to inventory") {
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if unanswered {
                Text("Answer the question above to see the new amounts.").foregroundStyle(.secondary)
            } else if let preview {
                let moved = preview.effects.filter { $0.before != $0.after }
                if moved.isEmpty {
                    Text(preview.changesNothing ? "Nothing has been changed yet." : "No spool amounts change.")
                        .foregroundStyle(.secondary)
                }
                ForEach(moved) { effect in
                    let difference = effect.after - effect.before
                    let amounts =
                        "\(effect.before.formatted) → \(effect.after.formatted) "
                        + "(\(difference > .zero ? "+" : "")\(difference.formatted))"
                    LabeledContent(effect.name) { Text(amounts).monospacedDigit() }
                        // Combining the children would leave a screen reader with the name and no amounts.
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(effect.name), \(amounts)")
                        .accessibilityIdentifier("correction.effect")
                }
                ForEach(preview.cautions, id: \.self) { caution in
                    Label(caution, systemImage: "info.circle").fixedSize(horizontal: false, vertical: true)
                }
                if !preview.cautions.isEmpty {
                    Toggle("I understand", isOn: $accepted).accessibilityIdentifier("correction.accept")
                }
            }
        }
    }

    private func load() {
        defer { loaded = true }
        guard mode == .edit, let execution, let revision = model.snapshot.revision(of: executionID) else { return }
        name = revision.name
        outcome = revision.outcome
        finishedAt = revision.finishedAt
        note = revision.note
        let text = revision.seconds.map { ($0 / 60).formatted(.number.grouping(.never)) } ?? ""
        minutes = text
        originalMinutes = (revision.seconds, text)

        let tools = model.snapshot.job(execution.jobID)?.metadata.tools ?? []
        // Tools the file needs but nothing was recorded for are offered too.
        let numbers = Set(revision.uses.map(\.tool))
            .union(tools.filter { ($0.grams ?? .zero) > .zero }.map(\.tool))
        lines = (numbers.isEmpty ? [0] : numbers.sorted()).map { tool in
            let use = revision.uses.first { $0.tool == tool }
            let grams = use?.grams ?? .zero
            let text = UserInput.text(grams)
            return Line(
                id: tool, material: tools.first { $0.tool == tool }?.material, spoolID: use?.spoolID,
                grams: text, measured: use?.basis == .measured, original: (grams, text, use?.basis ?? .declared))
        }
    }

    private func refreshPreview() async {
        guard loaded, let store = model.store else { return }
        accepted = false
        do {
            // Asked without the answers first, so a question stays on screen after it is answered.
            let asked = try await store.previewCorrection(try change(answering: false).get(), of: executionID)
            let answered = try await store.previewCorrection(try change(answering: true).get(), of: executionID)
            guard !Task.isCancelled else { return }
            questions = asked.questions
            preview = answered
            problem = nil
        } catch {
            guard !Task.isCancelled else { return }
            preview = nil
            problem = error.localizedDescription
        }
    }

    private func apply() async {
        guard let preview, case .success(let change) = change(answering: true) else { return }
        let id = executionID
        if await model.perform({ try await $0.applyCorrection(change, of: id, expecting: preview) }) {
            if mode == .delete { model.selectedExecutionID = nil }
            dismiss()
        }
    }
}
