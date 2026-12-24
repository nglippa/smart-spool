import CoreImage
import SmartSpoolKit
import XCTest

@testable import SmartSpool

@MainActor
final class AppTests: XCTestCase {
    private let spool = Spool(
        code: "SS-ABC234", manufacturer: "Prusament", productName: "PLA", material: "PLA", colorName: "Galaxy Black")

    private func decodeQR(_ image: CGImage) -> [String] {
        let detector = CIDetector(
            ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return (detector?.features(in: CIImage(cgImage: image)) ?? [])
            .compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }

    func testPrintedLabelScansBackToTheSpool() throws {
        let data = try XCTUnwrap(LabelRenderer.png(spool))
        let image = try XCTUnwrap(NSBitmapImageRep(data: data)?.cgImage)
        XCTAssertEqual(decodeQR(image), [LabelRenderer.link(for: spool)])
        XCTAssertEqual(image.width, Int(LabelRenderer.size.width * 300 / 72))
    }

    func testLabelSheetsPaginate() throws {
        let many = Array(repeating: spool, count: 40)
        for (stock, minimumPages) in [(LabelStock.single, 40), (.letter, 2), (.a4, 2)] {
            let data = try XCTUnwrap(LabelRenderer.pdf(many, stock: stock))
            let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(CGPDFDocument(provider)).numberOfPages, minimumPages)
        }
    }

    func testScannedTextFindsTheSpool() async throws {
        let model = AppModel(arguments: ["SmartSpool", "--demo"])
        await model.start()
        XCTAssertNil(model.fatalMessage)
        XCTAssertNil(model.snapshot.executions.first { $0.state.isFinished == false && $0.state != .imported })
        XCTAssertEqual(model.snapshot.executions.filter { $0.state.isFinished }.count, 10, "a demo print did not record")
        let first = try XCTUnwrap(model.snapshot.spools.first)
        for text in [first.code, first.code.lowercased(), first.id.uuidString, LabelRenderer.link(for: first), " \(first.code)\n"] {
            XCTAssertEqual(model.spool(matching: text)?.id, first.id, "did not match \(text)")
        }
        XCTAssertNil(model.spool(matching: "SS-NOPE00"))
    }

    func testTypedNumbers() {
        XCTAssertEqual(UserInput.number(" 843 g "), 843)
        XCTAssertEqual(UserInput.number("12.5"), 12.5)
        XCTAssertNil(UserInput.number("abc"))
        XCTAssertNil(UserInput.number(""))
        XCTAssertNil(UserInput.number("nan"))
    }
}
