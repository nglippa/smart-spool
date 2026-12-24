import CoreImage.CIFilterBuiltins
import PDFKit
import SmartSpoolKit
import SwiftUI
import UniformTypeIdentifiers

enum LabelStock: String, CaseIterable, Identifiable {
    case single = "One 62 × 29 mm label per page"
    case letter = "US Letter sheet"
    case a4 = "A4 sheet"
    var id: String { rawValue }
}

/// Draws labels with CoreGraphics so PDF, PNG and paper output are identical.
enum LabelRenderer {
    static let pointsPerMM: CGFloat = 72 / 25.4
    static let size = CGSize(width: 62 * pointsPerMM, height: 29 * pointsPerMM)

    static func link(for spool: Spool) -> String { "smartspool://spool/\(spool.id.uuidString)" }

    static func qr(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }

    /// Draws one label with its lower-left corner at the origin.
    static func draw(_ spool: Spool, in context: CGContext) {
        let inset: CGFloat = 5
        let side = size.height - inset * 2
        if let image = qr(link(for: spool)) {
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: inset, y: inset, width: side, height: side))
        }
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.current = previous }

        let x = inset * 2 + side
        let width = size.width - x - inset
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        func line(_ text: String, _ y: CGFloat, _ font: NSFont) {
            NSAttributedString(
                string: text,
                attributes: [.font: font, .foregroundColor: NSColor.black, .paragraphStyle: paragraph]
            )
            .draw(in: CGRect(x: x, y: y, width: width, height: font.pointSize * 1.3))
        }
        line(spool.manufacturer, size.height - inset - 10, .systemFont(ofSize: 8))
        line(spool.colorName.isEmpty ? spool.productName : spool.colorName, size.height - inset - 25, .boldSystemFont(ofSize: 11))
        line(
            [spool.material, "\(spool.diameterMM) mm"].joined(separator: " · "), size.height - inset - 38,
            .systemFont(ofSize: 8))
        // "PLA · 1.75 mm" is already printed above, so a product named only after its material adds nothing.
        if spool.productName.caseInsensitiveCompare(spool.material) != .orderedSame {
            line(spool.productName, size.height - inset - 49, .systemFont(ofSize: 7))
        }
        line(spool.code, inset, .monospacedSystemFont(ofSize: 10, weight: .semibold))
    }

    static func pdf(_ spools: [Spool], stock: LabelStock) -> Data? {
        let page: CGSize =
            switch stock {
            case .single: size
            case .letter: CGSize(width: 612, height: 792)
            case .a4: CGSize(width: 595, height: 842)
            }
        let margin: CGFloat = stock == .single ? 0 : 28
        let gap: CGFloat = stock == .single ? 0 : 6
        let columns = max(1, Int((page.width - margin * 2 + gap) / (size.width + gap)))
        let rows = max(1, Int((page.height - margin * 2 + gap) / (size.height + gap)))
        let perPage = columns * rows

        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: page)
        guard let consumer = CGDataConsumer(data: data),
            let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { return nil }
        for start in stride(from: 0, to: spools.count, by: perPage) {
            context.beginPDFPage(nil)
            for (index, spool) in spools[start..<min(start + perPage, spools.count)].enumerated() {
                context.saveGState()
                context.translateBy(
                    x: margin + CGFloat(index % columns) * (size.width + gap),
                    y: page.height - margin - size.height - CGFloat(index / columns) * (size.height + gap))
                context.clip(to: CGRect(origin: .zero, size: size))
                if stock != .single {
                    context.setStrokeColor(gray: 0.75, alpha: 1)
                    context.stroke(CGRect(origin: .zero, size: size), width: 0.5)
                }
                draw(spool, in: context)
                context.restoreGState()
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    /// One label at 300 dpi.
    static func png(_ spool: Spool) -> Data? {
        let scale: CGFloat = 300 / 72
        guard
            let context = CGContext(
                data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(.white)
        context.fill(CGRect(origin: .zero, size: size))
        draw(spool, in: context)
        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

struct LabelSheet: View {
    let spools: [Spool]
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("labelStock") private var stock = LabelStock.letter
    @State private var preview: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionTitle(spools.count == 1 ? "Label for \(spools[0].displayName)" : "Labels for \(spools.count) spools")
            if let preview {
                Image(nsImage: preview).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 180)
                    .border(.separator)
                    .accessibilityLabel("Label preview with QR code \(spools.first?.code ?? "")")
            }
            Picker("Paper", selection: $stock) {
                ForEach(LabelStock.allCases) { Text($0.rawValue).tag($0) }
            }
            Text("Any 2D (QR) barcode scanner that types like a keyboard can scan into the library search field. Laser-only 1D scanners cannot read QR codes.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Save PDF…") { save(LabelRenderer.pdf(spools, stock: stock), .pdf, "SmartSpool Labels.pdf") }
                if spools.count == 1 {
                    Button("Save PNG…") { save(LabelRenderer.png(spools[0]), .png, "\(spools[0].code).png") }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Print…", action: printLabels).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .modifier(ErrorAlert(inSheet: true))
        .onAppear { preview = spools.first.flatMap(LabelRenderer.png).flatMap(NSImage.init(data:)) }
    }

    private func save(_ data: Data?, _ type: UTType, _ name: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name
        guard let data, panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            model.alert = error.localizedDescription
        }
    }

    private func printLabels() {
        guard let data = LabelRenderer.pdf(spools, stock: stock), let document = PDFDocument(data: data),
            let operation = document.printOperation(for: .shared, scalingMode: .pageScaleNone, autoRotate: false)
        else {
            model.alert = "The labels could not be prepared for printing."
            return
        }
        operation.run()
    }
}
