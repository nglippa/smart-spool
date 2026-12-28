import SmartSpoolKit
import SwiftUI

private struct HistoryRow: Identifiable {
    let id: UUID
    let execution: PrintExecution
    let name: String
    let date: Date
    let state: String
    let used: Grams
    let cost: String
    let estimated: Bool
}

struct HistoryView: View {
    private enum Tab: String { case prints, deleted, activity }

    @Environment(AppModel.self) private var model
    @State private var tab = Tab.prints
    @State private var search = ""
    @State private var sortOrder = [KeyPathComparator(\HistoryRow.date, order: .reverse)]
    @State private var reopening: PrintExecution?

    private var rows: [HistoryRow] {
        let snapshot = model.snapshot
        let consumption = Dictionary(grouping: snapshot.consumption(), by: \.executionID)
        return snapshot.executions.filter(\.state.isFinished).compactMap { execution in
            let name = snapshot.name(of: execution)
            if !search.isEmpty && !name.localizedCaseInsensitiveContains(search) { return nil }
            if let spool = model.historySpoolID, !execution.assignments.contains(where: { $0.spoolID == spool }) {
                return nil
            }
            let entries = consumption[execution.id] ?? []
            return HistoryRow(
                id: execution.id, execution: execution, name: name,
                date: execution.finishedAt ?? execution.createdAt, state: execution.state.title,
                used: entries.map { -$0.delta }.total(), cost: snapshot.cost(of: entries).formatted,
                estimated: entries.contains { $0.basis == .estimated })
        }
        .sorted(using: sortOrder)
    }

    var body: some View {
        @Bindable var model = model
        let rows = rows
        VStack(spacing: 0) {
            if let spool = model.snapshot.spool(model.historySpoolID), tab == .prints {
                Banner(symbol: "line.3.horizontal.decrease.circle", text: "Prints using \(spool.displayName) (\(spool.code))") {
                    model.historySpoolID = nil
                }
            }
            if tab == .activity {
                activity
            } else if tab == .deleted {
                deleted
            } else if rows.isEmpty {
                ContentUnavailableView(
                    search.isEmpty ? "No finished prints yet" : "No matching prints",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Completed, failed and canceled prints appear here."))
            } else {
                Table(rows, selection: $model.selectedExecutionID, sortOrder: $sortOrder) {
                    TableColumn("Print", value: \.name) { row in
                        Text(row.execution.number > 1 ? "\(row.name) (print \(row.execution.number))" : row.name)
                    }
                    .width(min: 160, ideal: 260)
                    TableColumn("Finished", value: \.date) { row in
                        Text(row.date.formatted(date: .abbreviated, time: .shortened))
                    }
                    .width(min: 120, ideal: 150)
                    TableColumn("Outcome", value: \.state).width(min: 70, ideal: 90)
                    TableColumn("Filament", value: \.used) { row in
                        Text(row.used.formatted + (row.estimated ? " est." : "")).monospacedDigit()
                    }
                    .width(min: 80, ideal: 100)
                    TableColumn("Material cost", value: \.cost) { row in
                        Text(row.cost).monospacedDigit()
                    }
                    .width(min: 80, ideal: 100)
                }
                .onDeleteCommand {
                    if let id = model.selectedExecutionID { model.sheet = .correctPrint(id, .delete) }
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let row = rows.first(where: { ids.contains($0.id) }) {
                        Button("Edit Print…") { model.sheet = .correctPrint(row.id, .edit) }
                        Button("Print Again") {
                            let jobID = row.execution.jobID
                            Task {
                                if await model.perform({ try await $0.printAgain(jobID: jobID) }) {
                                    model.section = .jobs
                                    model.selectedExecutionID = nil
                                }
                            }
                        }
                        Button("Undo and Reopen…") { reopening = row.execution }
                        Divider()
                        Button("Delete Print…") { model.sheet = .correctPrint(row.id, .delete) }
                    }
                } primaryAction: { ids in
                    if let id = ids.first { model.sheet = .correctPrint(id, .edit) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Print History")
        .searchable(text: $search, prompt: "Search prints")
        .toolbar {
            Picker("Show", selection: $tab) {
                Text("Prints").tag(Tab.prints)
                Text("Deleted").tag(Tab.deleted)
                Text("All Inventory Activity").tag(Tab.activity)
            }
            .pickerStyle(.segmented)
            if tab == .prints, let row = rows.first(where: { $0.id == model.selectedExecutionID }) {
                Button("Edit", systemImage: "pencil") { model.sheet = .correctPrint(row.id, .edit) }
                    .help("Correct this print")
                Button("Delete", systemImage: "trash") { model.sheet = .correctPrint(row.id, .delete) }
                    .help("Delete this print and return its filament")
                Button("Print Again", systemImage: "repeat") {
                    let jobID = row.execution.jobID
                    Task {
                        if await model.perform({ try await $0.printAgain(jobID: jobID) }) {
                            model.section = .jobs
                            model.selectedExecutionID = nil
                        }
                    }
                }
                Button("Undo", systemImage: "arrow.uturn.backward") { reopening = row.execution }
                    .help("Undo the deduction and reopen this print")
            }
        }
        .confirmationDialog(
            "Reopen this print?", isPresented: Binding(get: { reopening != nil }, set: { if !$0 { reopening = nil } }),
            presenting: reopening
        ) { execution in
            Button("Undo Deduction and Reopen") {
                let id = execution.id
                model.run { try await $0.reopen(id) }
            }
        } message: { _ in
            Text("The deduction is reversed with new entries and the original stays in the history. A spool weighed since keeps its weighed amount.")
        }
    }

    @ViewBuilder private var deleted: some View {
        let snapshot = model.snapshot
        let prints = snapshot.deletedExecutions
            .filter { search.isEmpty || snapshot.name(of: $0).localizedCaseInsensitiveContains(search) }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
        if prints.isEmpty {
            ContentUnavailableView(
                "No deleted prints", systemImage: "trash",
                description: Text("A deleted print stays here so you can restore it."))
        } else {
            List(prints) { execution in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(snapshot.name(of: execution))
                        Text(
                            "Deleted \((execution.deletedAt ?? Date()).formatted(date: .abbreviated, time: .shortened))"
                                + " · used \((execution.removedUses ?? []).map(\.grams).total().formatted)"
                        )
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Restore…") { model.sheet = .correctPrint(execution.id, .restore) }
                }
            }
        }
    }

    private var activity: some View {
        let entries = model.snapshot.ledger.reversed().filter { entry in
            search.isEmpty
                || (model.snapshot.spool(entry.spoolID)?.displayName.localizedCaseInsensitiveContains(search) ?? false)
                || entry.note.localizedCaseInsensitiveContains(search)
        }
        let reversed = model.snapshot.reversedEntryIDs
        return List(entries) { entry in
            LedgerRow(entry: entry, isReversed: reversed.contains(entry.id), showSpool: true)
        }
        .overlay {
            if entries.isEmpty { ContentUnavailableView("No activity", systemImage: "list.bullet") }
        }
    }
}
