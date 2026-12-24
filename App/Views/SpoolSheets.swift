import SmartSpoolKit
import SwiftUI
import UniformTypeIdentifiers

struct SpoolEditor: View {
    enum Mode {
        case add
        case edit(Spool)
        case duplicate(Spool)
    }

    let mode: Mode
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var spool = Spool()
    @State private var net = "1000"
    @State private var remaining = ""
    @State private var empty = ""
    @State private var price = ""
    @State private var diameter = "1.75"
    @State private var nozzle = ""
    @State private var bed = ""
    @State private var threshold = ""
    @State private var photo: Data?
    @State private var photoChanged = false
    @State private var problem: String?

    private var isEditing: Bool { if case .edit = mode { true } else { false } }

    private var title: String {
        switch mode {
        case .add: "Add Spool"
        case .edit: "Edit Spool"
        case .duplicate: "Add Another Spool"
        }
    }

    var body: some View {
        Form {
            Section(title) {
                TextField("Manufacturer", text: $spool.manufacturer, prompt: Text("e.g. Prusament")).accessibilityLabel("Manufacturer")
                TextField("Product", text: $spool.productName, prompt: Text("e.g. PLA Galaxy")).accessibilityLabel("Product")
                HStack {
                    TextField("Material", text: $spool.material).accessibilityLabel("Material")
                    Menu("Common") {
                        ForEach(Material.presets, id: \.self) { name in
                            Button(name) { spool.material = name }
                        }
                    }
                    .fixedSize()
                }
                TextField("Color name", text: $spool.colorName, prompt: Text("e.g. Galaxy Black")).accessibilityLabel("Color name")
                ColorPicker(
                    "Color swatch",
                    selection: Binding(get: { Color(hex: spool.colorHex) }, set: { spool.colorHex = $0.hex }),
                    supportsOpacity: false)
                TextField("Diameter (mm)", text: $diameter).accessibilityLabel("Diameter (mm)")
            }
            Section("Weight") {
                TextField("Original net weight (g)", text: $net).accessibilityLabel("Original net weight (g)")
                if !isEditing {
                    TextField("Remaining now (g)", text: $remaining, prompt: Text("Same as original")).accessibilityLabel("Remaining now (g)")
                }
                TextField("Empty spool weight (g)", text: $empty, prompt: Text("Needed for weighing")).accessibilityLabel("Empty spool weight (g)")
                TextField("Low-stock warning at (g)", text: $threshold, prompt: Text("Use default")).accessibilityLabel("Low-stock warning at (g)")
            }
            Section("Purchase") {
                TextField("Price", text: $price).accessibilityLabel("Price")
                TextField("Currency code", text: $spool.currency).accessibilityLabel("Currency code")
                OptionalDate(title: "Purchase date", date: $spool.purchaseDate)
                TextField("Supplier", text: $spool.supplier).accessibilityLabel("Supplier")
                TextField("Product URL", text: $spool.productURL).accessibilityLabel("Product URL")
                TextField("Batch / lot", text: $spool.lot).accessibilityLabel("Batch / lot")
            }
            Section("Use and storage") {
                TextField("Storage location", text: $spool.location, prompt: Text("e.g. Dry box 1")).accessibilityLabel("Storage location")
                OptionalDate(title: "Opened", date: $spool.openedDate)
                OptionalDate(title: "Last dried", date: $spool.lastDriedDate)
                TextField("Nozzle temperature (°C)", text: $nozzle).accessibilityLabel("Nozzle temperature (°C)")
                TextField("Bed temperature (°C)", text: $bed).accessibilityLabel("Bed temperature (°C)")
                TextField("Notes", text: $spool.notes, axis: .vertical).accessibilityLabel("Notes").lineLimit(2...5)
                LabeledContent("Photo") {
                    HStack {
                        if let photo, let image = NSImage(data: photo) {
                            Image(nsImage: image).resizable().scaledToFit().frame(height: 48)
                                .accessibilityLabel("Spool photo")
                            Button("Remove") {
                                self.photo = nil
                                photoChanged = true
                            }
                        }
                        Button("Choose…", action: choosePhoto)
                    }
                }
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        .sheetButtons(confirm: isEditing ? "Save" : "Add", cancel: { dismiss() }, action: save)
        .frame(width: 520, height: 640)
        .task { await load() }
    }

    private func load() async {
        switch mode {
        case .add:
            spool.currency = model.snapshot.settings.currency
            return
        case .edit(let existing):
            spool = existing
            photo = try? await model.store?.photo(for: existing.id)
        case .duplicate(let source):
            // A new physical spool of the same product: nothing about the old one's use carries over.
            spool = source
            spool.id = UUID()
            spool.code = ""
            spool.createdAt = Date()
            spool.openedDate = nil
            spool.lastDriedDate = nil
            spool.purchaseDate = Date()
            spool.lot = ""
            spool.isArchived = false
            spool.importBatchID = nil
        }
        net = UserInput.text(spool.originalNetWeight)
        empty = UserInput.text(spool.emptySpoolWeight)
        threshold = UserInput.text(spool.lowStockThreshold)
        price = spool.purchasePrice.map { "\($0)" } ?? ""
        diameter = "\(spool.diameterMM)"
        nozzle = spool.nozzleTemperature.map(String.init) ?? ""
        bed = spool.bedTemperature.map(String.init) ?? ""
    }

    private func choosePhoto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url, let data = PhotoScaler.jpeg(from: url) else { return }
        photo = data
        photoChanged = true
    }

    private func save() async {
        problem = nil
        var updated = spool
        var invalid: [String] = []
        func optional(_ text: String, _ name: String) -> Double? {
            if text.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
            guard let value = UserInput.number(text), value >= 0 else {
                invalid.append(name)
                return nil
            }
            return value
        }
        guard let netValue = UserInput.number(net), netValue > 0 else {
            problem = "Enter the original net weight in grams."
            return
        }
        updated.originalNetWeight = Grams(netValue)
        updated.emptySpoolWeight = optional(empty, "empty spool weight").map { Grams($0) }
        updated.lowStockThreshold = optional(threshold, "low-stock warning").map { Grams($0) }
        updated.purchasePrice = optional(price, "price").map { Decimal(string: String($0)) ?? Decimal($0) }
        updated.diameterMM = optional(diameter, "diameter") ?? 0
        updated.nozzleTemperature = optional(nozzle, "nozzle temperature").map { Int(min($0, 999)) }
        updated.bedTemperature = optional(bed, "bed temperature").map { Int(min($0, 999)) }
        updated.currency = updated.currency.trimmingCharacters(in: .whitespaces).uppercased()
        if updated.currency.count != 3 { invalid.append("currency code (such as USD)") }
        let left = optional(remaining, "remaining weight")
        guard invalid.isEmpty else {
            problem = "Check the \(invalid.joined(separator: ", "))."
            return
        }

        let photo = photo
        let photoChanged = photoChanged
        let result = updated
        let editing = isEditing
        let saved = await model.perform { store in
            if editing {
                try await store.updateSpool(result)
                if photoChanged { try await store.setPhoto(photo, for: result.id) }
            } else {
                try await store.addSpool(NewSpool(result, remaining: left.map { Grams($0) }), photo: photo)
            }
        }
        if saved { dismiss() }
    }
}

struct OptionalDate: View {
    var title: String
    @Binding var date: Date?

    var body: some View {
        LabeledContent(title) {
            HStack {
                if date != nil {
                    DatePicker(
                        title, selection: Binding(get: { date ?? Date() }, set: { date = $0 }),
                        displayedComponents: .date
                    )
                    .labelsHidden()
                    Button("Clear") { date = nil }
                } else {
                    Button("Set Date") { date = Date() }
                }
            }
        }
    }
}

/// Keeps stored photos small so backups stay quick.
enum PhotoScaler {
    static func jpeg(from url: URL, maxPixels: CGFloat = 1200) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                ] as CFDictionary)
        else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }
}

struct WeighSheet: View {
    let spool: Spool
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var gross = ""
    @State private var note = ""

    private var net: Grams? {
        guard let empty = spool.emptySpoolWeight, let value = UserInput.number(gross) else { return nil }
        return Grams(value) - empty
    }

    var body: some View {
        Form {
            Section("Weigh \(spool.displayName)") {
                if let empty = spool.emptySpoolWeight {
                    TextField("Scale reading, spool and filament (g)", text: $gross).accessibilityLabel("Scale reading, spool and filament (g)")
                    LabeledContent("Empty spool", value: empty.formatted)
                    if let net {
                        if net < .zero {
                            Label("Lighter than the empty spool.", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.red)
                        } else {
                            LabeledContent("Filament left", value: net.formatted)
                            LabeledContent(
                                "Change from recorded",
                                value: (net - model.snapshot.remaining(spool.id)).formatted)
                        }
                    }
                    TextField("Note", text: $note).accessibilityLabel("Note")
                } else {
                    Text("Record the empty spool weight first: edit the spool and enter it.")
                }
            }
        }
        .formStyle(.grouped)
        .sheetButtons(confirm: "Record Weight", isDisabled: (net ?? -Grams(1)) < .zero, cancel: { dismiss() }) {
            guard let value = UserInput.number(gross) else { return }
            let id = spool.id
            let note = note
            if await model.perform({ try await $0.weigh(spoolID: id, gross: Grams(value), note: note) }) {
                dismiss()
            }
        }
        .frame(width: 440)
    }
}

struct AdjustSheet: View {
    private enum Action: String, CaseIterable, Identifiable {
        case maintenance = "Purge / maintenance"
        case waste = "Waste"
        case set = "Set remaining to"
        case add = "Add filament"
        var id: String { rawValue }
    }

    let spool: Spool
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var action = Action.maintenance
    @State private var amount = ""
    @State private var note = ""

    @State private var requestID = UUID()

    var body: some View {
        Form {
            Section("Adjust \(spool.displayName)") {
                LabeledContent("Recorded remaining", value: model.snapshot.remaining(spool.id).formatted)
                Picker("Reason", selection: $action) {
                    ForEach(Action.allCases) { Text($0.rawValue).tag($0) }
                }
                TextField("Grams", text: $amount).accessibilityLabel("Grams")
                TextField("Note", text: $note).accessibilityLabel("Note")
                if action == .waste || action == .maintenance, let count = model.snapshot.latestCount(spool.id) {
                    Text(
                        "Only record filament you are removing now. Anything already gone on \(count.entry.date.formatted(date: .abbreviated, time: .shortened)), when this spool's weight was last entered, is already allowed for."
                    )
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .sheetButtons(
            confirm: "Record", isDisabled: (UserInput.number(amount) ?? -1) < (action == .set ? 0 : 0.001),
            cancel: { dismiss() }, action: record
        )
        .frame(width: 440)
    }

    private func record() async {
        let requestID = requestID
        guard let value = UserInput.number(amount) else { return }
        let grams = Grams(value)
        let id = spool.id
        let note = note
        let action = action
        let saved = await model.perform { store in
            switch action {
            case .maintenance:
                try await store.adjust(spoolID: id, kind: .maintenance, delta: -grams, note: note, requestID: requestID)
            case .waste:
                try await store.adjust(spoolID: id, kind: .waste, delta: -grams, note: note, requestID: requestID)
            case .set: try await store.setRemaining(spoolID: id, to: grams, note: note)
            case .add:
                try await store.adjust(spoolID: id, kind: .manualAdjustment, delta: grams, note: note, requestID: requestID)
            }
        }
        if saved { dismiss() }
    }
}
