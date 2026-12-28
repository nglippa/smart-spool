import SmartSpoolKit
import SwiftUI

struct SpoolInspector: View {
    let spool: Spool
    @Environment(AppModel.self) private var model
    @State private var photo: Data?
    @State private var confirmRemove = false

    var body: some View {
        let snapshot = model.snapshot
        let remaining = snapshot.remaining(spool.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 16) {
                    SpoolGauge(colorHex: spool.colorHex, fraction: snapshot.fraction(of: spool))
                        .frame(width: 84, height: 84)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(remaining.formatted)
                            .font(.system(.title, design: .rounded, weight: .semibold)).monospacedDigit()
                        Text("of \(spool.originalNetWeight.formatted)").foregroundStyle(.secondary)
                        StatusLabel(status: snapshot.status(of: spool))
                    }
                    .accessibilityElement(children: .combine)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(spool.displayName).font(.headline)
                    Text(spool.code).monospaced().foregroundStyle(.secondary).textSelection(.enabled)
                }
                ViewThatFits {
                    HStack { actions }
                    VStack(alignment: .leading) { actions }
                }
                if let photo, let image = NSImage(data: photo) {
                    Image(nsImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityLabel("Photo of this spool")
                }
                Divider()
                details
                Divider()
                SectionTitle("History")
                ForEach(snapshot.ledger.filter { $0.spoolID == spool.id }.reversed()) { entry in
                    LedgerRow(entry: entry, isReversed: snapshot.reversedEntryIDs.contains(entry.id))
                }
                Divider()
                Button("Remove from Inventory…", role: .destructive) { confirmRemove = true }
            }
            .padding(16)
        }
        .task(id: spool) { photo = try? await model.store?.photo(for: spool.id) }
        .confirmationDialog("Remove \(spool.displayName)?", isPresented: $confirmRemove) {
            Button("Remove Spool", role: .destructive) {
                let id = spool.id
                model.run { try await $0.voidSpool(id) }
                model.selectedSpoolID = nil
            }
        } message: {
            Text("It disappears from inventory and totals. Its history is kept. To keep a finished spool visible, archive it instead.")
        }
    }

    @ViewBuilder private var actions: some View {
        Button("Weigh…") { model.sheet = .weigh(spool) }
        Button("Adjust…") { model.sheet = .adjust(spool) }
        Button("Edit…") { model.sheet = .editSpool(spool) }
        // Icon only, so all four fit on one row at the inspector's usual width.
        Menu("More", systemImage: "ellipsis") { SpoolMenu(spools: [spool]) }.labelStyle(.iconOnly).fixedSize()
    }

    private var details: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
            row("Material", spool.material)
            row("Diameter", "\(spool.diameterMM) mm")
            row("Location", spool.location)
            row("Empty spool", spool.emptySpoolWeight?.formatted)
            row("Price", spool.purchasePrice?.formatted(.currency(code: spool.currency)))
            row(
                "Value left",
                spool.materialCost(of: model.snapshot.remaining(spool.id))?.formatted(.currency(code: spool.currency)))
            row("Purchased", spool.purchaseDate?.formatted(date: .abbreviated, time: .omitted))
            row("Opened", spool.openedDate?.formatted(date: .abbreviated, time: .omitted))
            row("Last dried", spool.lastDriedDate?.formatted(date: .abbreviated, time: .omitted))
            row("Nozzle", spool.nozzleTemperature.map { "\($0) °C" })
            row("Bed", spool.bedTemperature.map { "\($0) °C" })
            row("Supplier", spool.supplier)
            row("Lot", spool.lot)
            if let url = URL(string: spool.productURL), ["http", "https"].contains(url.scheme?.lowercased()) {
                GridRow {
                    Text("Product").foregroundStyle(.secondary)
                    Link("Open page", destination: url)
                }
            }
            row("Notes", spool.notes)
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

struct LedgerRow: View {
    let entry: LedgerEntry
    var isReversed: Bool
    var showSpool = false
    @Environment(AppModel.self) private var model
    @State private var confirm = false

    /// Print entries are undone by reopening the print; system corrections are not reversible by hand.
    private var canReverse: Bool {
        !isReversed && entry.reversesID == nil && entry.executionID == nil
            && [.manualAdjustment, .maintenance, .waste, .weighing, .stockCount].contains(entry.kind)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.kind.title).strikethrough(isReversed)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text((entry.delta > .zero ? "+" : "") + entry.delta.formatted).monospacedDigit().strikethrough(isReversed)
            if canReverse {
                Button("Reverse", systemImage: "arrow.uturn.backward") { confirm = true }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help("Reverse this entry")
            }
        }
        .accessibilityElement(children: .combine)
        .contextMenu {
            if canReverse { Button("Reverse Entry…") { confirm = true } }
        }
        .confirmationDialog("Reverse this entry?", isPresented: $confirm) {
            Button("Reverse") {
                let id = entry.id
                model.run { try await $0.reverse(entryID: id) }
            }
        } message: {
            Text("A matching entry is added. The original stays in the history.")
        }
    }

    private var subtitle: String {
        var parts = [entry.date.formatted(date: .abbreviated, time: .shortened), entry.basis.title]
        if showSpool, let spool = model.snapshot.spool(entry.spoolID) { parts.insert(spool.displayName, at: 0) }
        if isReversed { parts.append("Reversed") }
        if !entry.note.isEmpty { parts.append(entry.note) }
        return parts.joined(separator: " · ")
    }
}
