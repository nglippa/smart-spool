import SmartSpoolKit
import SwiftUI

struct SpoolRow: Identifiable {
    let id: UUID
    let spool: Spool
    let name: String
    let manufacturer: String
    let material: String
    let color: String
    let location: String
    let remaining: Grams
    let fraction: Double
    let status: StockStatus
}

struct LibraryView: View {
    private enum Layout: String { case gallery, table }

    @Environment(AppModel.self) private var model
    @AppStorage("libraryLayout") private var layout = Layout.gallery
    @State private var search = ""
    @State private var material = ""
    @State private var manufacturer = ""
    @State private var color = ""
    @State private var location = ""
    @State private var status = "active"
    @State private var minimum = ""
    @State private var maximum = ""
    @State private var showInspector = true
    @State private var sortOrder = [KeyPathComparator(\SpoolRow.name)]

    private var rows: [SpoolRow] {
        let snapshot = model.snapshot
        let low = UserInput.number(minimum).map { Grams($0) }
        let high = UserInput.number(maximum).map { Grams($0) }
        return snapshot.visibleSpools.compactMap { spool -> SpoolRow? in
            let remaining = snapshot.remaining(spool.id)
            let state = snapshot.status(of: spool)
            switch status {
            case "active": if spool.isArchived { return nil }
            case "all": break
            default: if state.rawValue != status { return nil }
            }
            if !material.isEmpty && spool.material != material { return nil }
            if !manufacturer.isEmpty && spool.manufacturer != manufacturer { return nil }
            if !color.isEmpty && spool.colorName != color { return nil }
            if !location.isEmpty && spool.location != location { return nil }
            if let low, remaining < low { return nil }
            if let high, remaining > high { return nil }
            if !search.isEmpty {
                let haystack = [
                    spool.code, spool.manufacturer, spool.productName, spool.material, spool.colorName,
                    spool.location, spool.supplier, spool.lot, spool.notes,
                ].joined(separator: " ")
                // A scanned label types a code or link.
                if model.spool(matching: search)?.id != spool.id,
                    !search.split(separator: " ").allSatisfy({ haystack.localizedCaseInsensitiveContains($0) })
                {
                    return nil
                }
            }
            return SpoolRow(
                id: spool.id, spool: spool, name: spool.displayName, manufacturer: spool.manufacturer,
                material: spool.material, color: spool.colorName, location: spool.location, remaining: remaining,
                fraction: snapshot.fraction(of: spool), status: state)
        }
        .sorted(using: sortOrder)
    }

    private var isFiltered: Bool {
        !search.isEmpty || !material.isEmpty || !manufacturer.isEmpty || !color.isEmpty || !location.isEmpty
            || status != "active" || !minimum.isEmpty || !maximum.isEmpty
    }

    var body: some View {
        let rows = rows
        VStack(spacing: 0) {
            filterBar
            Divider()
            if model.snapshot.visibleSpools.isEmpty {
                ContentUnavailableView {
                    Label("No spools yet", systemImage: "circle.circle")
                } description: {
                    Text("Add a spool, or import the spreadsheet you already keep.")
                } actions: {
                    Button("Add Spool") { model.sheet = .addSpool }.buttonStyle(.borderedProminent)
                    Button("Import Spreadsheet…") { model.chooseSpreadsheet() }
                }
            } else if rows.isEmpty {
                ContentUnavailableView {
                    Label("No matching spools", systemImage: "line.3.horizontal.decrease.circle")
                } actions: {
                    Button("Clear Filters", action: clearFilters)
                }
            } else if layout == .gallery {
                gallery(rows)
            } else {
                table(rows)
            }
        }
        .navigationTitle("Filament Library")
        .navigationSubtitle("\(rows.count) spool\(rows.count == 1 ? "" : "s"), \(rows.map(\.remaining).total().formatted)")
        .searchable(text: $search, prompt: "Search or scan a label")
        .toolbar {
            Picker("Layout", selection: $layout) {
                Label("Gallery", systemImage: "square.grid.2x2").tag(Layout.gallery)
                Label("Table", systemImage: "tablecells").tag(Layout.table)
            }
            .pickerStyle(.segmented)
            Button("Add Spool", systemImage: "plus") { model.sheet = .addSpool }
            Button("Print Labels", systemImage: "qrcode") { model.sheet = .labels(rows.map(\.spool)) }
                .help("Print labels for the spools shown")
                .disabled(rows.isEmpty)
            Button("Inspector", systemImage: "sidebar.trailing") { showInspector.toggle() }
        }
        .inspector(isPresented: $showInspector) {
            Group {
                if let spool = model.snapshot.spool(model.selectedSpoolID), !spool.isVoided {
                    SpoolInspector(spool: spool).id(spool.id)
                } else {
                    ContentUnavailableView("No spool selected", systemImage: "circle.dashed")
                }
            }
            .inspectorColumnWidth(min: 260, ideal: 300, max: 380)
        }
    }

    private func clearFilters() {
        search = ""
        material = ""
        manufacturer = ""
        color = ""
        location = ""
        status = "active"
        minimum = ""
        maximum = ""
    }

    private var filterBar: some View {
        FlowLayout(spacing: 12) {
            filterPicker("Material", selection: $material, values: model.snapshot.visibleSpools.map(\.material))
            filterPicker("Maker", selection: $manufacturer, values: model.snapshot.visibleSpools.map(\.manufacturer))
            filterPicker("Color", selection: $color, values: model.snapshot.visibleSpools.map(\.colorName))
            filterPicker("Location", selection: $location, values: model.snapshot.visibleSpools.map(\.location))
            Picker("Status", selection: $status) {
                Text("Not archived").tag("active")
                Text("All").tag("all")
                ForEach(StockStatus.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
            }
            .fixedSize()
            HStack(spacing: 4) {
                Text("Grams")
                TextField("min", text: $minimum).frame(width: 56).accessibilityLabel("Minimum remaining grams")
                Text("–")
                TextField("max", text: $maximum).frame(width: 56).accessibilityLabel("Maximum remaining grams")
            }
            if isFiltered {
                Button("Clear", action: clearFilters)
            }
        }
        .controlSize(.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func filterPicker(_ title: String, selection: Binding<String>, values: [String]) -> some View {
        Picker(title, selection: selection) {
            Text("Any").tag("")
            ForEach(Set(values).filter { !$0.isEmpty }.sorted(), id: \.self) { Text($0).tag($0) }
        }
        .fixedSize()
    }

    private func gallery(_ rows: [SpoolRow]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                ForEach(rows) { row in
                    Button {
                        model.selectedSpoolID = row.id
                        showInspector = true
                    } label: {
                        SpoolTile(row: row, isSelected: model.selectedSpoolID == row.id)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { SpoolMenu(spool: row.spool) }
                }
            }
            .padding(16)
        }
    }

    private func table(_ rows: [SpoolRow]) -> some View {
        @Bindable var model = model
        return Table(rows, selection: $model.selectedSpoolID, sortOrder: $sortOrder) {
            TableColumn("Spool", value: \.name) { row in
                HStack {
                    Swatch(colorHex: row.spool.colorHex)
                    Text(row.name)
                }
            }
            .width(min: 180, ideal: 240)
            TableColumn("Material", value: \.material).width(min: 60, ideal: 70)
            TableColumn("Remaining", value: \.remaining) { row in
                Text(row.remaining.formatted).monospacedDigit()
            }
            .width(min: 70, ideal: 90)
            TableColumn("%", value: \.fraction) { row in
                Text(row.fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
            .width(min: 40, ideal: 50)
            TableColumn("Status", value: \.status.rawValue) { row in StatusLabel(status: row.status) }
                .width(min: 80, ideal: 90)
            TableColumn("Location", value: \.location).width(min: 70, ideal: 100)
            TableColumn("Code", value: \.spool.code) { row in Text(row.spool.code).monospaced() }
                .width(min: 80, ideal: 90)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let spool = model.snapshot.spool(ids.first) { SpoolMenu(spool: spool) }
        } primaryAction: { ids in
            if let spool = model.snapshot.spool(ids.first) { model.sheet = .editSpool(spool) }
        }
    }
}

struct SpoolTile: View {
    @Environment(AppModel.self) private var model
    let row: SpoolRow
    var isSelected: Bool

    var body: some View {
        VStack(spacing: 8) {
            SpoolGauge(colorHex: row.spool.colorHex, fraction: row.fraction).frame(height: 96)
            VStack(spacing: 2) {
                Text(row.color.isEmpty ? row.name : row.color).font(.headline).lineLimit(1)
                Text([row.manufacturer, row.material].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text("\(row.remaining.formatted) · \(row.fraction.formatted(.percent.precision(.fractionLength(0))))")
                    .font(.callout).monospacedDigit()
                StatusLabel(status: row.status).font(.caption)
                    .opacity(row.status == .inStock ? 0 : 1)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(.quaternary.opacity(isSelected ? 0.9 : 0.35), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: isSelected ? 2 : 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(row.name), \(row.material), \(row.remaining.formatted) left, "
                + "\(Int((row.fraction * 100).rounded())) percent, \(row.status.title)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

struct SpoolMenu: View {
    @Environment(AppModel.self) private var model
    let spool: Spool

    var body: some View {
        Button("Edit…") { model.sheet = .editSpool(spool) }
        Button("Weigh…") { model.sheet = .weigh(spool) }
        Button("Adjust…") { model.sheet = .adjust(spool) }
        Button("Add Another Like This…") { model.sheet = .duplicateSpool(spool) }
        Button("Label…") { model.sheet = .labels([spool]) }
        Divider()
        Button(spool.isArchived ? "Unarchive" : "Archive") {
            let id = spool.id
            let archived = !spool.isArchived
            model.run { try await $0.setArchived(archived, spoolID: id) }
        }
    }
}
