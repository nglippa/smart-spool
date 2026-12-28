import Foundation

public enum SpreadsheetField: String, CaseIterable, Sendable, Identifiable {
    case manufacturer, productName, material, colorName, colorHex, diameter, originalWeight, remainingWeight,
        usedWeight, grossWeight, emptyWeight, price, currency, purchaseDate, openedDate, location, supplier,
        productURL, lot, nozzleTemperature, bedTemperature, notes, quantity, lastDriedDate, archived

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .manufacturer: "Manufacturer"
        case .productName: "Product name"
        case .material: "Material"
        case .colorName: "Color"
        case .colorHex: "Color hex code"
        case .diameter: "Diameter"
        case .originalWeight: "Original weight"
        case .remainingWeight: "Remaining weight"
        case .usedWeight: "Used weight"
        case .grossWeight: "Weight with spool"
        case .emptyWeight: "Empty spool weight"
        case .price: "Price"
        case .currency: "Currency"
        case .purchaseDate: "Purchase date"
        case .openedDate: "Opened date"
        case .location: "Location"
        case .supplier: "Supplier"
        case .productURL: "Product link"
        case .lot: "Lot or batch"
        case .nozzleTemperature: "Nozzle temperature"
        case .bedTemperature: "Bed temperature"
        case .notes: "Notes"
        case .quantity: "Quantity"
        case .lastDriedDate: "Last dried"
        case .archived: "Archived"
        }
    }

    /// Header spellings that identify the field, most specific first.
    var synonyms: [String] {
        switch self {
        case .manufacturer:
            ["manufacturer", "brand", "brand name", "filament brand", "vendor", "make", "maker", "mfg", "mfr", "company"]
        case .productName:
            ["product name", "filament name", "product", "name", "product line", "series", "line", "model", "filament", "item"]
        case .material:
            ["material", "filament type", "material type", "type", "plastic", "polymer"]
        case .colorName:
            ["color name", "colour name", "color", "colour", "filament color", "filament colour"]
        case .colorHex:
            ["color hex", "colour hex", "hex", "hex code", "hex color", "hex colour", "color code", "colour code", "swatch"]
        case .diameter: ["diameter", "filament diameter", "dia", "diam"]
        case .originalWeight:
            ["original weight", "original net weight", "net weight", "initial weight", "starting weight",
             "start weight", "full weight", "filament weight", "spool size", "weight"]
        case .remainingWeight:
            ["remaining weight", "weight remaining", "remaining", "weight left", "amount left", "amount remaining",
             "remaining filament", "filament remaining", "filament left", "grams left", "grams remaining", "left",
             "current weight", "current", "in stock"]
        case .usedWeight:
            ["used weight", "weight used", "used", "amount used", "filament used", "grams used", "consumed", "total used"]
        case .grossWeight:
            ["gross weight", "weight with spool", "total weight", "scale weight", "scale reading", "measured weight",
             "gross", "weighed"]
        case .emptyWeight:
            ["empty spool weight", "empty weight", "spool empty weight", "tare weight", "tare", "empty spool",
             "core weight", "empty"]
        case .price:
            ["price", "cost", "purchase price", "unit price", "price paid", "paid", "cost per spool", "spool cost",
             "price per spool"]
        case .currency: ["currency", "curr"]
        case .purchaseDate:
            ["purchase date", "date purchased", "date of purchase", "purchased", "date bought", "bought", "order date",
             "date acquired", "acquired", "date"]
        case .openedDate: ["opened date", "date opened", "open date", "opened", "first used"]
        case .location: ["location", "storage location", "storage", "shelf", "bin", "box", "dry box", "drybox", "where", "stored"]
        case .supplier: ["supplier", "store", "shop", "retailer", "seller", "purchased from", "bought from", "where bought", "source"]
        case .productURL: ["product url", "url", "link", "product link", "website"]
        case .lot: ["lot", "lot number", "lot no", "batch", "batch number", "batch no", "lot batch"]
        case .nozzleTemperature:
            ["nozzle temperature", "nozzle temp", "nozzle", "print temp", "print temperature", "hotend temp",
             "hotend temperature", "extruder temp"]
        case .bedTemperature: ["bed temperature", "bed temp", "bed"]
        case .notes: ["notes", "note", "comments", "comment", "remarks", "description"]
        case .quantity: ["quantity", "qty", "number of spools", "spools", "how many", "count"]
        case .lastDriedDate: ["last dried", "last dried date", "date dried", "dried"]
        case .archived: ["archived"]
        }
    }

    public var isWeight: Bool {
        [.originalWeight, .remainingWeight, .usedWeight, .grossWeight, .emptyWeight].contains(self)
    }
}

public enum WeightUnit: String, CaseIterable, Sendable {
    case grams, kilograms, pounds, ounces

    var gramsPerUnit: Double {
        switch self {
        case .grams: 1
        case .kilograms: 1000
        case .pounds: 453.59237
        case .ounces: 28.349523125
        }
    }

    init?(word: String) {
        switch word {
        case "g", "gr", "gm", "gms", "gram", "grams": self = .grams
        case "kg", "kgs", "kilo", "kilos", "kilogram", "kilograms": self = .kilograms
        case "lb", "lbs", "pound", "pounds": self = .pounds
        case "oz", "ounce", "ounces": self = .ounces
        default: return nil
        }
    }
}

public enum DateOrder: String, CaseIterable, Sendable {
    case monthFirst, dayFirst
}

public struct ColumnMapping: Sendable, Equatable {
    /// Zero-based index into `Sheet.rows`; -1 when the sheet has no header row.
    public var headerRow: Int
    /// Zero-based column index for each mapped field.
    public var columns: [SpreadsheetField: Int]
    public var weightUnit: WeightUnit
    public var dateOrder: DateOrder
    public var currency: String
    public var defaultMaterial: String
    /// Full spool size for rows that give none.
    public var defaultOriginalWeight = Grams(1000)
    /// Empty reel weight for rows that give none; `nil` means unknown.
    public var defaultEmptyWeight: Grams?
    /// Filled into rows that give none. A missing diameter is otherwise 1.75 mm.
    public var defaultManufacturer = ""
    public var defaultLocation = ""
    public var defaultDiameterMM: Double?
    /// Units the user set for one column's bare numbers.
    public var unitOverrides: [SpreadsheetField: WeightUnit] = [:]

    public init(
        headerRow: Int = 0, columns: [SpreadsheetField: Int] = [:], weightUnit: WeightUnit = .grams,
        dateOrder: DateOrder = .monthFirst, currency: String = "USD", defaultMaterial: String = ""
    ) {
        self.headerRow = headerRow
        self.columns = columns
        self.weightUnit = weightUnit
        self.dateOrder = dateOrder
        self.currency = currency
        self.defaultMaterial = defaultMaterial
    }
}

public struct ImportRow: Identifiable, Sendable {
    /// Row number as shown by a spreadsheet (starting at 1).
    public var id: Int
    /// Several when the quantity is above one; empty when there are errors.
    public var spools: [NewSpool]
    public var errors: [String]
    public var warnings: [String]
    /// Matches a spool already in inventory.
    public var isDuplicate: Bool
    public var summary: String
    /// The same failures as `errors`, with the cell at fault.
    public var problems: [RowProblem] = []
    /// Nothing said how much was left, so the spool is taken to be full.
    public var assumedFull = false
    /// Nothing said how big the spool was, so the default size was used.
    public var assumedSize = false
    /// Set when the row is not a spool at all.
    public var skipped: SkipReason?
}

public struct RowProblem: Sendable, Hashable {
    public var field: SpreadsheetField
    /// Zero-based column, when the field has one.
    public var column: Int?
    public var columnName: String
    public var value: String
    public var reason: String
    public var suggestion: String
    /// Information a spool needs that nothing supplies.
    public var isMissing = false
    /// Another value that would also settle the row.
    public var alternative: SpreadsheetField?
}
