import Foundation

public enum CSVExporter {
    public static func inventory(_ snapshot: LibrarySnapshot) -> String {
        var rows = [
            [
                "Code", "Manufacturer", "Product", "Material", "Color", "Color Hex", "Diameter (mm)",
                "Original Weight (g)", "Remaining Weight (g)", "Empty Spool Weight (g)", "Price", "Currency",
                "Purchase Date", "Opened Date", "Location", "Supplier", "Product URL", "Lot",
                "Nozzle Temperature", "Bed Temperature", "Notes", "Last Dried", "Archived",
            ]
        ]
        for spool in snapshot.spools where !spool.isVoided {
            rows.append([
                spool.code, spool.manufacturer, spool.productName, spool.material, spool.colorName, spool.colorHex,
                "\(spool.diameterMM)", grams(spool.originalNetWeight), grams(snapshot.remaining(spool.id)),
                spool.emptySpoolWeight.map(grams) ?? "", spool.purchasePrice.map { "\($0)" } ?? "", spool.currency,
                spool.purchaseDate.map(ValueParsing.isoDay) ?? "", spool.openedDate.map(ValueParsing.isoDay) ?? "",
                spool.location, spool.supplier, spool.productURL, spool.lot,
                spool.nozzleTemperature.map(String.init) ?? "", spool.bedTemperature.map(String.init) ?? "",
                spool.notes, spool.lastDriedDate.map(ValueParsing.isoDay) ?? "", spool.isArchived ? "Yes" : "No",
            ])
        }
        return text(rows)
    }

    public static func ledger(_ snapshot: LibrarySnapshot) -> String {
        var rows = [
            [
                "Date", "Spool Code", "Spool", "Entry", "Change (g)", "Basis", "Print Job", "Gross Weight (g)",
                "Note", "Reversed",
            ]
        ]
        let spools = Dictionary(snapshot.spools.map { ($0.id, $0) }) { first, _ in first }
        let executions = Dictionary(snapshot.executions.map { ($0.id, $0) }) { first, _ in first }
        let jobs = Dictionary(snapshot.jobs.map { ($0.id, $0) }) { first, _ in first }
        let reversed = snapshot.reversedEntryIDs
        let calendar = ValueParsing.calendar
        for entry in snapshot.ledger {
            let spool = spools[entry.spoolID]
            let time = calendar.dateComponents([.hour, .minute], from: entry.date)
            let job = entry.executionID.flatMap { executions[$0] }.flatMap { jobs[$0.jobID] }
            rows.append([
                ValueParsing.isoDay(entry.date) + String(format: " %02d:%02d", time.hour ?? 0, time.minute ?? 0),
                spool?.code ?? "", spool?.displayName ?? "", entry.kind.title, grams(entry.delta), entry.basis.title,
                job?.name ?? "", entry.grossWeight.map(grams) ?? "", entry.note,
                reversed.contains(entry.id) ? "Yes" : "",
            ])
        }
        return text(rows)
    }

    /// Exact decimal grams, without trailing zeros.
    private static func grams(_ value: Grams) -> String {
        let magnitude = value.milligrams.magnitude
        var result = (value.milligrams < 0 ? "-" : "") + String(magnitude / 1000)
        if magnitude % 1000 != 0 {
            var fraction = String(format: "%03d", Int(magnitude % 1000))
            while fraction.hasSuffix("0") { fraction.removeLast() }
            // "2.345" would read back as two thousand grams; a fourth digit keeps it a decimal.
            if fraction.count == 3 { fraction += "0" }
            result += "." + fraction
        }
        return result
    }

    private static func text(_ rows: [[String]]) -> String {
        rows.map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    static func field(_ value: String) -> String {
        var value = value
        // Stop spreadsheets from running a cell as a formula; plain signed numbers stay numbers.
        if let first = value.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(first), Double(value) == nil {
            value = "'" + value
        }
        let special = value.unicodeScalars.contains { ",;\"\t\r\n".unicodeScalars.contains($0) }
        guard special || value.hasPrefix(" ") || value.hasSuffix(" ") else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
