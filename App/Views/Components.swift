import SmartSpoolKit
import SwiftUI

extension Color {
    init(hex: String) {
        var value: UInt64 = 0
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        if digits.count != 6 || !Scanner(string: digits).scanHexInt64(&value) { value = 0x808080 }
        self.init(
            .sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255)
    }

    var hex: String {
        guard let color = NSColor(self).usingColorSpace(.sRGB) else { return "#808080" }
        return String(
            format: "#%02X%02X%02X", Int((color.redComponent * 255).rounded()),
            Int((color.greenComponent * 255).rounded()), Int((color.blueComponent * 255).rounded()))
    }
}

/// A spool seen face-on. The winding's area is proportional to the filament left.
struct SpoolGauge: View {
    var colorHex: String
    var fraction: Double

    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            let hub = size * 0.34
            let flange = size
            let wound = (hub * hub + (pow(flange * 0.92, 2) - hub * hub) * min(max(fraction, 0), 1)).squareRoot()
            ZStack {
                Circle().fill(.quaternary.opacity(0.6))
                Circle().strokeBorder(.tertiary, lineWidth: max(1, size * 0.025))
                if fraction > 0 {
                    Circle().fill(Color(hex: colorHex)).frame(width: wound, height: wound)
                    Circle().strokeBorder(.primary.opacity(0.25), lineWidth: 1).frame(width: wound, height: wound)
                }
                Circle().fill(Color(nsColor: .windowBackgroundColor)).frame(width: hub, height: hub)
                Circle().strokeBorder(.secondary, lineWidth: max(1, size * 0.025)).frame(width: hub, height: hub)
                Circle().fill(.secondary).frame(width: size * 0.09, height: size * 0.09)
            }
            .frame(width: size, height: size)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

struct Swatch: View {
    var colorHex: String
    var size: CGFloat = 12

    var body: some View {
        Circle()
            .fill(Color(hex: colorHex))
            .overlay(Circle().strokeBorder(.primary.opacity(0.3), lineWidth: 1))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Status as symbol plus word, never colour alone.
struct StatusLabel: View {
    var status: StockStatus

    var body: some View {
        switch status {
        case .inStock: Label("In stock", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        case .low: Label("Low", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .depleted: Label("Empty", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
        case .archived: Label("Archived", systemImage: "archivebox").foregroundStyle(.secondary)
        }
    }
}

struct SectionTitle: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.headline).accessibilityAddTraits(.isHeader)
    }
}

/// A headline figure. Typography carries the hierarchy; no container.
struct Figure: View {
    var label: String
    var value: String
    var caption: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.system(.title, design: .rounded, weight: .semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
            if let caption {
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

enum UserInput {
    /// Accepts the user's decimal separator as well as "." and ignores a trailing unit.
    static func number(_ text: String) -> Double? {
        var trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        if trimmed.hasSuffix("g") { trimmed = String(trimmed.dropLast()).trimmingCharacters(in: .whitespaces) }
        guard !trimmed.isEmpty else { return nil }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        let result = formatter.number(from: trimmed)?.doubleValue ?? Double(trimmed.replacingOccurrences(of: ",", with: "."))
        return result.flatMap { $0.isFinite ? $0 : nil }
    }

    static func text(_ grams: Grams?) -> String {
        grams.map { $0.value.formatted(.number.grouping(.never).precision(.fractionLength(0...3))) } ?? ""
    }
}

func durationText(_ seconds: Int?) -> String {
    guard let seconds else { return "—" }
    return Duration.seconds(seconds).formatted(.units(allowed: [.days, .hours, .minutes], width: .narrow))
}

extension View {
    /// Standard sheet layout: content with a button row under a divider.
    func sheetButtons(
        confirm: String, isDisabled: Bool = false, cancel: @escaping () -> Void,
        action: @escaping @MainActor () async -> Void
    ) -> some View {
        VStack(spacing: 0) {
            self
            Divider()
            SheetButtonRow(confirm: confirm, isDisabled: isDisabled, cancel: cancel, action: action)
        }
        .modifier(ErrorAlert(inSheet: true))
    }
}

private struct SheetButtonRow: View {
    var confirm: String
    var isDisabled: Bool
    var cancel: () -> Void
    var action: @MainActor () async -> Void
    /// Set before the save starts, so a double click or repeated Return cannot save twice.
    @State private var isSaving = false

    var body: some View {
        HStack {
            Spacer()
            Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction).disabled(isSaving)
            Button(confirm) {
                guard !isSaving else { return }
                isSaving = true
                Task {
                    await action()
                    isSaving = false
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(isDisabled || isSaving)
        }
        .padding(16)
    }
}

/// 1. Errors must appear on whatever is frontmost: an alert behind a sheet is invisible.
struct ErrorAlert: ViewModifier {
    var inSheet: Bool
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .alert(
                "SmartSpool",
                isPresented: Binding(
                    get: { model.alert != nil && (inSheet || model.openSheets == 0) },
                    set: { if !$0 { model.alert = nil } })
            ) {
                Button("OK") {}
            } message: {
                Text(model.alert ?? "")
            }
            .onAppear { if inSheet { model.openSheets += 1 } }
            .onDisappear { if inSheet { model.openSheets -= 1 } }
    }
}

/// Left-to-right layout that wraps, so controls stay visible in narrow windows and large text.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var used: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing / 2
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            used = max(used, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return (frames, CGSize(width: used, height: y + rowHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(subviews, width: bounds.width).frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size))
        }
    }
}
