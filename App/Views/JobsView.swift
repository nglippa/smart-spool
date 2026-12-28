import SmartSpoolKit
import SwiftUI

struct JobsView: View {
    @Environment(AppModel.self) private var model

    private var open: [PrintExecution] {
        model.snapshot.executions.filter { !$0.state.isFinished }.sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        @Bindable var model = model
        let open = open
        Group {
            if open.isEmpty {
                ContentUnavailableView {
                    Label("No open print jobs", systemImage: "tray")
                } description: {
                    Text("Import a G-code or binary G-code file, or drag one onto this window.\nNothing is deducted until you confirm a print.")
                } actions: {
                    Button("Import G-code…") { model.chooseSliceFiles() }.buttonStyle(.borderedProminent)
                    Button("Record a Print by Hand…") { model.sheet = .recordPrint(nil) }
                }
            } else {
                HSplitView {
                    List(open, selection: $model.selectedExecutionID) { execution in
                        ExecutionListRow(execution: execution).tag(execution.id)
                    }
                    .frame(minWidth: 220, idealWidth: 280, maxWidth: 380)
                    // A job can arrive from the slicer while the list is open, and macOS
                    // gives an inserted row the default one-line height.
                    .environment(\.defaultMinListRowHeight, 40)
                    Group {
                        if let execution = open.first(where: { $0.id == model.selectedExecutionID }) {
                            JobDetail(execution: execution).id(execution.id)
                        } else {
                            ContentUnavailableView("Select a print job", systemImage: "sidebar.left")
                        }
                    }
                    .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                }
                .onAppear {
                    if !open.contains(where: { $0.id == model.selectedExecutionID }) {
                        model.selectedExecutionID = open.first?.id
                    }
                }
            }
        }
        .navigationTitle("Print Jobs")
        .toolbar {
            Button("Import G-code", systemImage: "square.and.arrow.down") { model.chooseSliceFiles() }
            Button("Record Print", systemImage: "plus") { model.sheet = .recordPrint(nil) }
        }
    }
}

struct ExecutionListRow: View {
    let execution: PrintExecution
    @Environment(AppModel.self) private var model

    var body: some View {
        let job = model.snapshot.job(execution.jobID)
        VStack(alignment: .leading, spacing: 2) {
            Text(model.snapshot.name(of: execution)).lineLimit(1)
            HStack(spacing: 6) {
                Text(execution.state.title)
                if execution.number > 1 { Text("print \(execution.number)") }
                if let grams = job?.metadata.totalGrams { Text("\(grams.formatted) est.") }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

struct JobDetail: View {
    let execution: PrintExecution
    @Environment(AppModel.self) private var model
    @State private var confirmDelete = false

    private var job: PrintJob? { model.snapshot.job(execution.jobID) }

    var body: some View {
        if let job {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.snapshot.name(of: execution)).font(.title2.weight(.semibold)).textSelection(.enabled)
                        Text("\(execution.state.title) · added \(execution.createdAt.formatted(date: .abbreviated, time: .shortened))")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(job.metadata.warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle")
                    }
                    actions
                    Divider()
                    filament(job)
                    Divider()
                    SlicerFacts(job: job)
                    Divider()
                    Button("Delete Job…", role: .destructive) { confirmDelete = true }
                }
                .padding(20)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .confirmationDialog("Delete “\(job.name)”?", isPresented: $confirmDelete) {
                Button("Delete Job", role: .destructive) {
                    let id = job.id
                    model.run { try await $0.deleteJob(id) }
                }
            } message: {
                Text("Only jobs that never used filament can be deleted.")
            }
        }
    }

    private var actions: some View {
        let id = execution.id
        return ViewThatFits {
            HStack { stateButtons(id) }
            VStack(alignment: .leading) { stateButtons(id) }
        }
    }

    @ViewBuilder private func stateButtons(_ id: UUID) -> some View {
        if execution.state == .imported {
            Button("Mark as Planned") { model.run { try await $0.setState(.planned, of: id) } }
        }
        if execution.state != .printing {
            Button("Start Printing") { model.run { try await $0.setState(.printing, of: id) } }
        }
        Button("Completed…") { model.sheet = .finish(execution, .completed) }
            .buttonStyle(.borderedProminent)
        Button("Failed…") { model.sheet = .finish(execution, .failed) }
        Button("Canceled…") { model.sheet = .finish(execution, .canceled) }
    }

    private func filament(_ job: PrintJob) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Filament")
            if job.metadata.tools.isEmpty {
                Text("The file did not say how much filament it needs. Enter the amount when you finish the print.")
                    .foregroundStyle(.secondary)
                ToolRow(execution: execution, usage: ToolUsage(tool: 0))
            }
            ForEach(job.metadata.tools.filter { ($0.grams ?? Grams(1)) > .zero }) { usage in
                ToolRow(execution: execution, usage: usage)
            }
            shortages(job)
        }
    }

    @ViewBuilder private func shortages(_ job: PrintJob) -> some View {
        let snapshot = model.snapshot
        let needs = Dictionary(
            job.metadata.tools.compactMap { usage -> (UUID, Grams)? in
                guard let grams = usage.grams, let spool = execution.spoolID(forTool: usage.tool) else { return nil }
                return (spool, grams)
            }, uniquingKeysWith: +)
        let allAssigned = job.metadata.tools.allSatisfy {
            ($0.grams ?? .zero) == .zero || execution.spoolID(forTool: $0.tool) != nil
        }
        let short = needs.compactMap { id, need -> (Spool, Grams)? in
            guard let spool = snapshot.spool(id), snapshot.remaining(id) < need else { return nil }
            return (spool, need - snapshot.remaining(id))
        }
        ForEach(short, id: \.0.id) { spool, missing in
            Label(
                "Not enough on \(spool.displayName): about \(missing.formatted) short.",
                systemImage: "exclamationmark.triangle.fill"
            )
            .foregroundStyle(.red)
        }
        if short.isEmpty && allAssigned && !needs.isEmpty {
            Label("The chosen spools have enough filament (by slicer estimate).", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        }
    }
}

struct ToolRow: View {
    let execution: PrintExecution
    let usage: ToolUsage
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if let hex = usage.colorHex { Swatch(colorHex: hex) }
                Text("Tool \(usage.tool + 1)").fontWeight(.medium)
                Text(
                    [usage.material, usage.profile, usage.grams.map { "\($0.formatted) est." }]
                        .compactMap { $0 }.joined(separator: " · ")
                )
                .foregroundStyle(.secondary).lineLimit(1)
            }
            SpoolPicker(
                title: "Spool for tool \(usage.tool + 1)", material: usage.material,
                selection: Binding(
                    get: { execution.spoolID(forTool: usage.tool) },
                    set: { spoolID in
                        var assignments = execution.assignments.filter { $0.tool != usage.tool }
                        if let spoolID { assignments.append(ToolAssignment(tool: usage.tool, spoolID: spoolID)) }
                        let id = execution.id
                        let updated = assignments
                        model.run { try await $0.assign(updated, to: id) }
                    }))
            if let material = usage.material, let spool = model.snapshot.spool(execution.spoolID(forTool: usage.tool)),
                spool.material.caseInsensitiveCompare(material) != .orderedSame
            {
                Label("Sliced for \(material), but this spool is \(spool.material).", systemImage: "info.circle")
                    .font(.caption)
            }
        }
    }
}

/// Spools with stock, those matching the sliced material first.
struct SpoolPicker: View {
    var title: String
    var material: String?
    @Binding var selection: UUID?
    @Environment(AppModel.self) private var model

    private var spools: [Spool] {
        let snapshot = model.snapshot
        let counted = snapshot.spoolsNeedingCountAnswer(executionID: nil)
        return snapshot.spools
            .filter { spool in
                spool.id == selection
                    || (!spool.isArchived && !spool.isVoided
                        && (snapshot.remaining(spool.id) > .zero || counted.contains(spool.id)))
            }
            .sorted {
                let first = $0.material.caseInsensitiveCompare(material ?? "") == .orderedSame
                let second = $1.material.caseInsensitiveCompare(material ?? "") == .orderedSame
                return first == second ? $0.displayName < $1.displayName : first
            }
    }

    var body: some View {
        Picker(title, selection: $selection) {
            Text("Choose a spool").tag(UUID?.none)
            ForEach(spools) { spool in
                Text("\(spool.displayName) · \(spool.material) · \(model.snapshot.remaining(spool.id).formatted) · \(spool.code)")
                    .tag(UUID?.some(spool.id))
            }
        }
        .accessibilityLabel(title)
    }
}

struct SlicerFacts: View {
    let job: PrintJob

    var body: some View {
        let metadata = job.metadata
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
            row("File", job.fileName)
            row("Slicer", [metadata.slicerName, metadata.slicerVersion].compactMap { $0 }.joined(separator: " "))
            row("Printer profile", metadata.printerModel)
            row("Estimated time", metadata.estimatedSeconds.map { durationText($0) })
            row("Estimated filament", metadata.totalGrams?.formatted)
            row(
                "Estimated length",
                metadata.tools.contains { $0.lengthMM != nil }
                    ? String(format: "%.2f m", metadata.tools.compactMap(\.lengthMM).reduce(0, +) / 1000) : nil)
            row(
                "Temperatures",
                metadata.tools.compactMap { usage -> String? in
                    guard let nozzle = usage.nozzleTemperature, (usage.grams ?? Grams(1)) > .zero else { return nil }
                    return "T\(usage.tool + 1): \(nozzle) °C" + (usage.bedTemperature.map { ", bed \($0) °C" } ?? "")
                }.joined(separator: "; "))
            row("Slicer's cost estimate", metadata.totalCost.map { $0.formatted(.number.precision(.fractionLength(2))) })
        }
    }

    @ViewBuilder private func row(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow {
                Text(title).foregroundStyle(.secondary)
                Text(value).textSelection(.enabled)
            }
        }
    }
}
