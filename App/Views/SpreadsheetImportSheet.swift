import SmartSpoolKit
import SwiftUI

struct SpreadsheetImportSheet: View {
    let url: URL
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var sheets: [SmartSpoolKit.Sheet] = []
    @State private var sheetIndex = 0
    @State private var mapping: ColumnMapping?
    @State private var includeDuplicates = false
    @State private var failure: String?
    @State private var isImporting = false

    private var sheet: SmartSpoolKit.Sheet? { sheets.indices.contains(sheetIndex) ? sheets[sheetIndex] : nil }

    private var rows: [ImportRow] {
        guard let sheet, let mapping else { return [] }
        return SpreadsheetImporter.preview(sheet, mapping: mapping, existing: model.snapshot.visibleSpools)
    }

    private var headers: [String] {
        guard let sheet, let mapping else { return [] }
        let width = sheet.rows.map(\.count).max() ?? 0
        let header = sheet.rows.indices.contains(mapping.headerRow) ? sheet.rows[mapping.headerRow] : []
        return (0..<width).map { index in
            let name = index < header.count ? header[index] : ""
            return name.isEmpty ? "Column \(index + 1)" : name
        }
    }

    var body: some View {
        let rows = rows
        let chosen = rows.filter { $0.errors.isEmpty && (includeDuplicates || !$0.isDuplicate) }
        let count = chosen.reduce(0) { $0 + $1.spools.count }
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Import from \(url.lastPathComponent)").font(.headline)
                    Text("Check which column is which. Nothing is added until you press Import.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if sheets.count > 1 {
                    Picker("Worksheet", selection: $sheetIndex) {
                        ForEach(sheets.indices, id: \.self) { Text(sheets[$0].name).tag($0) }
                    }
                    .fixedSize()
                    .onChange(of: sheetIndex) { guess() }
                }
            }
            .padding(16)
            Divider()
            if let failure {
                ContentUnavailableView(
                    "This file could not be read", systemImage: "doc.badge.ellipsis", description: Text(failure))
            } else if mapping == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    mappingForm.frame(minWidth: 300, idealWidth: 320, maxWidth: 360)
                    preview(rows).frame(minWidth: 460, maxWidth: .infinity)
                }
            }
            Divider()
            HStack {
                Toggle("Also import likely duplicates", isOn: $includeDuplicates)
                Spacer()
                Text(
                    "\(rows.count { !$0.errors.isEmpty }) with errors, \(rows.count { $0.isDuplicate }) already in inventory"
                )
                .foregroundStyle(.secondary)
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import \(count) Spool\(count == 1 ? "" : "s")") { run(chosen) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(count == 0 || isImporting)
            }
            .padding(16)
        }
        .frame(width: 900, height: 600)
        .modifier(ErrorAlert(inSheet: true))
        .task { await load() }
    }

    private var mappingForm: some View {
        Form {
            if let mapping {
                Section("Layout") {
                    Stepper(
                        mapping.headerRow < 0 ? "No header row" : "Headings on row \(mapping.headerRow + 1)",
                        value: binding(\.headerRow, default: 0), in: -1...max(0, (sheet?.rows.count ?? 1) - 1))
                    Picker("Weights are in", selection: binding(\.weightUnit, default: .grams)) {
                        ForEach(WeightUnit.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    Picker("Dates are written", selection: binding(\.dateOrder, default: .monthFirst)) {
                        Text("Month/day/year").tag(DateOrder.monthFirst)
                        Text("Day/month/year").tag(DateOrder.dayFirst)
                    }
                    TextField("Currency", text: binding(\.currency, default: "USD")).accessibilityLabel("Currency")
                    TextField("Material if blank", text: binding(\.defaultMaterial, default: "")).accessibilityLabel("Material if blank")
                }
                Section("Columns") {
                    ForEach(SpreadsheetField.allCases) { field in
                        Picker(
                            field.title,
                            selection: Binding<Int>(
                                get: { self.mapping?.columns[field] ?? -1 },
                                set: { self.mapping?.columns[field] = $0 < 0 ? nil : $0 })
                        ) {
                            Text("Not in file").tag(-1)
                            ForEach(headers.indices, id: \.self) { Text(headers[$0]).tag($0) }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func binding<T>(_ path: WritableKeyPath<ColumnMapping, T>, default fallback: T) -> Binding<T>
    where T: Sendable {
        Binding(get: { mapping?[keyPath: path] ?? fallback }, set: { mapping?[keyPath: path] = $0 })
    }

    private func preview(_ rows: [ImportRow]) -> some View {
        List(rows) { row in
            HStack(alignment: .firstTextBaseline) {
                Text("\(row.id)").monospacedDigit().foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.summary)
                    ForEach(row.errors, id: \.self) {
                        Label($0, systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.caption)
                    }
                    ForEach(row.warnings, id: \.self) {
                        Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                    }
                    if row.isDuplicate {
                        Label("Looks like a spool you already have", systemImage: "doc.on.doc").font(.caption)
                    }
                }
            }
            .opacity(row.errors.isEmpty && (includeDuplicates || !row.isDuplicate) ? 1 : 0.6)
            .accessibilityElement(children: .combine)
        }
        .overlay {
            if rows.isEmpty { ContentUnavailableView("No rows below the headings", systemImage: "tablecells") }
        }
    }

    private func load() async {
        let url = url
        do {
            sheets = try await Task.detached { try SpreadsheetReader.read(url: url) }.value
            // Start on the first worksheet that has something in it.
            sheetIndex = sheets.firstIndex { !$0.rows.isEmpty } ?? 0
            guess()
            if mapping == nil { failure = "The file has no rows." }
        } catch {
            failure = error.localizedDescription
        }
    }

    private func guess() {
        mapping = sheet.map { SpreadsheetImporter.guess($0, currency: model.snapshot.settings.currency) }
    }

    private func run(_ rows: [ImportRow]) {
        guard !isImporting else { return }
        isImporting = true
        let spools = rows.flatMap(\.spools)
        let name = url.lastPathComponent
        let backups = model.paths.backups
        let isDemo = model.isDemo
        Task {
            let saved = await model.perform { store in
                // A restore point from just before the import.
                if !isDemo {
                    let stamp = Int(Date().timeIntervalSince1970)
                    try await store.backup(
                        to: backups.appendingPathComponent(
                            "SmartSpool-before-import-\(stamp).\(InventoryStore.backupExtension)"))
                }
                try await store.importSpools(spools, fileName: name)
            }
            if saved {
                model.section = .library
                model.notice = "Imported \(spools.count) spools. You can undo this import in Settings."
                dismiss()
            }
            isImporting = false
        }
    }
}
