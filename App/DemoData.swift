import Foundation
import SmartSpoolKit

/// Sample inventory for `--demo`. Lives only in an in-memory store.
enum DemoData {
    static func load(into store: InventoryStore) async throws {
        let now = Date()
        func ago(_ days: Int) -> Date { now.addingTimeInterval(-Double(days) * 86_400) }
        // maker, product, material, color, hex, remaining, price, location
        let samples: [(String, String, String, String, String, Double, Decimal, String)] = [
            ("Prusament", "PLA", "PLA", "Galaxy Black", "#2B2B30", 1000, 29.99, "Dry box A"),
            ("Prusament", "PETG", "PETG", "Prusa Orange", "#FA6831", 1000, 29.99, "Dry box A"),
            ("Polymaker", "PolyTerra", "PLA", "Sakura Pink", "#E8A7B8", 1000, 19.99, "Shelf 2"),
            ("Prusament", "ASA", "ASA", "Jet Black", "#101012", 850, 35.99, "Dry box B"),
            ("Overture", "TPU 95A", "TPU", "Clear Blue", "#3C7DD9", 420, 24.99, "Shelf 1"),
            ("Hatchbox", "PLA", "PLA", "True White", "#F4F4F0", 220, 22.00, "Shelf 2"),
            ("Prusament", "PLA", "PLA", "Simply Green", "#3E8E4F", 180, 29.99, "Shelf 1"),
            ("eSun", "PLA+", "PLA+", "Fire Red", "#C8262E", 600, 21.50, "Shelf 2"),
        ]
        var spools: [Spool] = []
        for (index, sample) in samples.enumerated() {
            let spool = Spool(
                manufacturer: sample.0, productName: sample.1, material: sample.2, colorName: sample.3,
                colorHex: sample.4, originalNetWeight: Grams(1000), emptySpoolWeight: Grams(193),
                purchasePrice: sample.6, purchaseDate: ago(200 - index * 12), location: sample.7,
                createdAt: ago(200 - index * 12))
            spools.append(try await store.addSpool(NewSpool(spool, remaining: Grams(sample.5))))
        }
        // name, spool, grams, hours, days ago, outcome
        let prints: [(String, Int, Double, Double, Int, ExecutionState)] = [
            ("Filament dry box latch", 0, 38, 2.1, 150, .completed),
            ("Raspberry Pi case", 1, 96, 5.0, 118, .completed),
            ("Planter, hexagonal", 2, 240, 11.5, 92, .completed),
            ("Fan duct", 3, 41, 2.4, 70, .failed),
            ("Fan duct", 3, 62, 3.6, 69, .completed),
            ("Phone stand", 5, 55, 3.1, 44, .completed),
            ("Cable clips x20", 7, 64, 3.3, 27, .completed),
            ("Vase", 6, 120, 6.2, 12, .completed),
            ("Gridfinity bins", 0, 310, 14.0, 6, .completed),
            ("Watch band", 4, 18, 1.4, 2, .completed),
        ]
        for print in prints {
            let spool = spools[print.1]
            var metadata = SliceMetadata(
                estimatedSeconds: Int(print.3 * 3600),
                tools: [ToolUsage(tool: 0, grams: Grams(print.2), material: spool.material)])
            // Sliced after the part-used spools were added, so none of these needs the weighing question.
            metadata.slicedAt = ago(print.4)
            let job = PrintJob(name: print.0, metadata: metadata, importedAt: ago(print.4))
            guard let execution = try await store.addJob(job).execution else { continue }
            try await store.finish(
                execution.id, as: print.5,
                consumption: [Consumption(tool: 0, spoolID: spool.id, grams: Grams(print.2), basis: .estimated)],
                date: ago(print.4))
        }
        let pending = PrintJob(
            name: "Two-color keychain",
            source: .file,
            metadata: SliceMetadata(
                slicerName: "PrusaSlicer", slicerVersion: "2.9", printerModel: "MK4S", estimatedSeconds: 5400,
                tools: [
                    ToolUsage(tool: 0, grams: Grams(14.2), material: "PLA", colorHex: "#2B2B30"),
                    ToolUsage(tool: 1, grams: Grams(3.8), material: "PLA", colorHex: "#F4F4F0"),
                ]))
        _ = try await store.addJob(pending)
    }
}
