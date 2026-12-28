import Foundation

/// How sure the matcher is about a column.
public enum MatchConfidence: String, Sendable, Codable {
    /// The heading says what the column is.
    case reliable
    /// Applied, but worth checking: a close spelling, or judged from the cells.
    case suggested
    /// Could be more than one thing. Nothing is applied until the user chooses.
    case ambiguous
    case unmapped
}

public struct ColumnAnalysis: Sendable, Equatable, Identifiable {
    /// Zero-based column index.
    public var id: Int
    public var header: String
    /// The first few distinct values, for showing to the user.
    public var samples: [String]
    public var confidence: MatchConfidence
    /// Set for reliable and suggested columns.
    public var field: SpreadsheetField?
    /// What an ambiguous column could be.
    public var candidates: [SpreadsheetField]
    /// Why, in plain words, when there is something to say.
    public var reason: String?
}

/// Deterministic, offline column recognition. Headings are read first; cell contents confirm, veto or,
/// for columns that do not move stock, suggest.
public enum ColumnMatcher {
    private static let sampleLimit = 500

    // MARK: - Entry point

    public static func analyze(header: [String], rows: ArraySlice<[String]>) -> [ColumnAnalysis] {
        let width = max(header.count, rows.prefix(sampleLimit).map(\.count).max() ?? 0)
        var columns = (0..<width).map { index -> Column in
            let name = index < header.count ? header[index].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let values = rows.prefix(sampleLimit).compactMap { row -> String? in
                guard index < row.count else { return nil }
                let value = row[index].trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty || ["-", "–", "—", "n/a", "na", "?"].contains(value.lowercased()) ? nil : value
            }
            return Column(index: index, header: name, profile: Profile(values))
        }
        // Only headings that say which weight they are count as accounting for one.
        let named = columns.filter { !isVagueWeightHeading($0.header) }
            .compactMap { headerGuess($0.header).first }.filter { $0.score >= 0.75 }.map(\.field)
        let context = Context(
            hasEmptySpool: named.contains(.emptyWeight), hasOriginal: named.contains(.originalWeight),
            hasAmount: named.contains(.remainingWeight) || named.contains(.usedWeight))
        for index in columns.indices {
            columns[index].verdict = verdict(for: columns[index], context)
        }
        resolveConflicts(&columns)
        return columns.map { column in
            var seen = Set<String>()
            return ColumnAnalysis(
                id: column.index, header: column.header,
                samples: Array(column.profile.values.filter { seen.insert($0).inserted }.prefix(3)),
                confidence: column.verdict.confidence, field: column.verdict.field,
                candidates: column.verdict.candidates, reason: column.verdict.reason)
        }
    }

    // MARK: - Headings

    struct HeaderGuess: Equatable {
        var field: SpreadsheetField
        /// 1 exact, 0.9 the same words, 0.8 the words plus filler, 0.75 a telling word, 0.7 a near spelling.
        var score: Double
    }

    /// Words that add nothing to what a column is.
    private static let filler: Set<String> = [
        "the", "of", "in", "a", "my", "filament", "spool", "roll", "reel", "est", "estimated", "approx",
        "approximate", "per", "new", "info", "details",
    ]

    private static let abbreviations: [String: String] = [
        "mfg": "manufacturer", "mfr": "manufacturer", "manuf": "manufacturer", "qty": "quantity",
        "wt": "weight", "wgt": "weight", "amt": "amount", "temp": "temperature", "temps": "temperature",
        "dia": "diameter", "diam": "diameter", "loc": "location", "colour": "color", "colours": "color",
        "colors": "color", "orig": "original", "init": "initial", "rem": "remaining", "remain": "remaining",
        "curr": "currency", "desc": "description", "num": "number", "purch": "purchase",
        "materials": "material", "brands": "brand",
    ]

    /// Spellings beyond `SpreadsheetField.synonyms`.
    private static let extraSynonyms: [SpreadsheetField: [String]] = [
        .manufacturer: ["brand mfg", "brand manufacturer", "manufacturer brand", "made by"],
        .material: [
            "filament kind", "material kind", "kind", "plastic type", "polymer type", "composition", "filament material",
        ],
        .colorName: ["color finish", "color name finish", "shade", "colorway"],
        .remainingWeight: [
            "amount left", "stock left", "stock remaining", "left over", "leftover", "remaining amount",
            "weight remain", "how much left", "remaining grams", "g left", "g remaining", "kg left", "kg remaining",
        ],
        .usedWeight: ["used so far", "total consumed", "amount consumed", "g used", "kg used"],
        .originalWeight: ["full spool weight", "full roll weight", "roll size", "size", "original amount", "new weight"],
        .grossWeight: ["weight on scale", "weight including spool", "weight incl spool", "with spool"],
        .emptyWeight: ["empty reel weight", "reel weight", "empty reel", "spool tare"],
        .price: ["amount paid", "cost paid", "purchase cost"],
        .supplier: ["bought at", "ordered from"],
        .location: ["kept", "stored in", "drawer"],
        .quantity: ["number of rolls", "rolls", "number on hand", "units"],
        .notes: ["memo"],
    ]

    /// Headings that name a weight without saying which one.
    private static let vagueWeights: [String: [SpreadsheetField]] = {
        let all: [SpreadsheetField] = [.originalWeight, .remainingWeight, .grossWeight, .usedWeight]
        let now: [SpreadsheetField] = [.remainingWeight, .grossWeight]
        let reel: [SpreadsheetField] = [.originalWeight, .emptyWeight, .grossWeight]
        return [
            "weight": all, "filament weight": all, "spool weight": reel, "weight of spool": reel, "grams": all,
            "g": all, "kg": all, "amount": all + [.quantity], "stock": [.remainingWeight, .quantity],
            "in stock": [.remainingWeight, .quantity], "on hand": [.remainingWeight, .quantity],
            "inventory": [.remainingWeight, .quantity], "available": [.remainingWeight, .quantity], "current": now,
            "current weight": now, "now": now, "total": all + [.price, .quantity],
            "total weight": [.originalWeight, .grossWeight], "full weight": [.originalWeight, .grossWeight],
            "net": [.originalWeight, .remainingWeight],
        ]
    }()

    /// Words that, alone or in a longer heading, only ever describe one thing.
    private static let keywords: [(words: Set<String>, field: SpreadsheetField)] = [
        (["remaining"], .remainingWeight), (["left"], .remainingWeight), (["used"], .usedWeight),
        (["consumed"], .usedWeight), (["empty"], .emptyWeight), (["tare"], .emptyWeight),
        (["gross"], .grossWeight), (["original"], .originalWeight), (["initial"], .originalWeight),
        (["starting"], .originalWeight), (["brand"], .manufacturer), (["manufacturer"], .manufacturer),
        (["material"], .material), (["plastic"], .material), (["color"], .colorName), (["price"], .price),
        (["cost"], .price), (["quantity"], .quantity), (["location"], .location), (["notes"], .notes),
        (["diameter"], .diameter), (["nozzle"], .nozzleTemperature), (["bed"], .bedTemperature),
    ]

    private static let countedThings: Set<String> = ["spools", "rolls", "reels"]

    private static let countingWords: Set<String> = [
        "#", "no", "nr", "number", "quantity", "count", "of", "on", "hand", "owned", "in", "stock", "i", "have", "my",
        "total", "how", "many", "the", "filament",
    ]

    /// "# Rolls", "No. of spools", "Spools on hand".
    private static func isCountHeading(_ normalized: String) -> Bool {
        let words = tokens(normalized.replacingOccurrences(of: "#", with: " # "))
        return words.contains(where: countedThings.contains)
            && words.allSatisfy { countedThings.contains($0) || countingWords.contains($0) }
    }

    /// The heading talks about counting, though not in words known to mean quantity.
    private static func mentionsCounting(_ header: String) -> Bool {
        let words = tokens(header.lowercased().split { !$0.isLetter }.joined(separator: " "))
        return words.contains {
            countedThings.contains($0) || ["spool", "roll", "reel", "quantity", "count"].contains($0)
        }
    }

    private static func tokens(_ text: String) -> [String] {
        text.split(separator: " ").map { abbreviations[String($0)] ?? String($0) }
    }

    private static func synonyms(_ field: SpreadsheetField) -> [String] {
        field.synonyms + (extraSynonyms[field] ?? [])
    }

    static func isVagueWeightHeading(_ header: String) -> Bool {
        let normalized = SpreadsheetImporter.normalizedHeader(header)
        return vagueWeights[normalized] != nil || vagueWeights[tokens(normalized).joined(separator: " ")] != nil
    }

    /// Candidate fields for a heading, best first.
    static func headerGuess(_ header: String) -> [HeaderGuess] {
        let normalized = SpreadsheetImporter.normalizedHeader(header)
        guard !normalized.isEmpty else { return [] }
        let words = tokens(normalized)
        let core = words.filter { !filler.contains($0) }
        var best: [SpreadsheetField: Double] = [:]
        func offer(_ field: SpreadsheetField, _ score: Double) {
            best[field] = max(best[field] ?? 0, score)
        }
        for field in SpreadsheetField.allCases {
            for synonym in synonyms(field) {
                let other = tokens(synonym)
                if normalized == synonym {
                    offer(field, 1)
                } else if words.sorted() == other.sorted() {
                    offer(field, 0.9)
                } else if !core.isEmpty && core.sorted() == other.filter({ !filler.contains($0) }).sorted() {
                    offer(field, 0.8)
                }
            }
        }
        if isCountHeading(normalized) { offer(.quantity, 0.9) }
        if best.isEmpty {
            // One heading, several ideas: "Brand / Maker", "Color & Finish", "Grams left (approx)".
            let present = Set(words)
            for keyword in keywords where keyword.words.isSubset(of: present) {
                offer(keyword.field, 0.75)
            }
            // "Color Hex" is the code, not the color; "Date opened" is not an amount.
            if present.contains("hex") || present.contains("code") { best[.colorName] = nil }
            if present.contains("date") {
                best = best.filter { [.purchaseDate, .openedDate, .lastDriedDate].contains($0.key) }
            }
            if present.contains("temperature") {
                best = best.filter { [.nozzleTemperature, .bedTemperature].contains($0.key) }
            }
        }
        if best.isEmpty {
            for field in SpreadsheetField.allCases {
                for synonym in synonyms(field) where isNearSpelling(normalized, synonym) {
                    offer(field, 0.7)
                }
            }
        }
        return best.map { HeaderGuess(field: $0.key, score: $0.value) }
            .sorted { ($0.score, $1.field.rawValue) > ($1.score, $0.field.rawValue) }
    }

    /// One typing slip in a word long enough that it cannot turn into another word by accident.
    static func isNearSpelling(_ first: String, _ second: String) -> Bool {
        let a = Array(first)
        let b = Array(second)
        guard min(a.count, b.count) >= 5, abs(a.count - b.count) <= 1, a != b, a.first == b.first else { return false }
        var start = 0
        while start < min(a.count, b.count), a[start] == b[start] { start += 1 }
        var end = 0
        while end < min(a.count, b.count) - start, a[a.count - 1 - end] == b[b.count - 1 - end] { end += 1 }
        let left = Array(a[start..<(a.count - end)])
        let right = Array(b[start..<(b.count - end)])
        if left.count <= 1 && right.count <= 1 { return true }
        // Two letters swapped.
        return left.count == 2 && right.count == 2 && left == right.reversed()
    }

    // MARK: - Contents

    static let manufacturers: Set<String> = [
        "prusament", "prusa", "hatchbox", "esun", "overture", "polymaker", "polyterra", "polylite", "sunlu",
        "bambu", "bambu lab", "eryone", "amazon basics", "inland", "matterhackers", "colorfabb", "fillamentum",
        "jayo", "elegoo", "creality", "anycubic", "geeetech", "duramic", "tinmorry", "kingroon", "flashforge",
        "protopasta", "atomic filament", "push plastic", "fiberlogy", "extrudr", "spectrum", "3dxtech", "ninjatek",
        "siraya tech", "voxelpla", "siddament", "ziro", "gizmo dorks", "novamaker", "ttyt3d",
    ]

    static let materialWords: Set<String> = [
        "pla", "pla+", "petg", "pet", "abs", "asa", "tpu", "tpe", "nylon", "pa", "pa6", "pa12", "pc", "pva", "hips",
        "pctg", "pp", "pom", "peek", "pei",
    ]

    static let colorWords: Set<String> = [
        "black", "white", "grey", "gray", "silver", "red", "orange", "yellow", "green", "blue", "purple", "violet",
        "pink", "brown", "beige", "gold", "bronze", "copper", "cyan", "teal", "turquoise", "magenta", "navy", "lime",
        "olive", "maroon", "ivory", "cream", "natural", "clear", "transparent", "charcoal", "anthracite", "tan",
        "sand", "mint", "lavender", "coral", "crimson",
    ]

    /// Full-roll sizes sold, in grams.
    static let rollSizes: Set<Double> = [
        100, 200, 250, 300, 400, 500, 600, 700, 750, 800, 850, 900, 1000, 1100, 1200, 2000, 2200, 2300, 2500, 3000,
        4000, 4500, 5000, 8000, 10000,
    ]

    struct Profile {
        let values: [String]
        var numbers: [Double] = []
        /// Values written with a weight unit.
        var weighted = 0
        var lengths = 0
        var percents = 0
        var links = 0
        var hexes = 0
        var materials = 0
        var brands = 0
        var colors = 0

        init(_ values: [String]) {
            self.values = values
            for value in values {
                let lower = value.lowercased()
                if lower.hasPrefix("http") || lower.hasPrefix("www.") { links += 1 }
                if value.hasPrefix("#") && ValueParsing.normalizedHex(value) != nil { hexes += 1 }
                let words = lower.replacingOccurrences(of: "pet-g", with: "petg")
                    .split { !$0.isLetter && !$0.isNumber && $0 != "+" }.map(String.init)
                if words.contains(where: materialWords.contains) { materials += 1 }
                if manufacturers.contains(lower) { brands += 1 }
                if words.contains(where: colorWords.contains) { colors += 1 }
                // "312 g", "45%", "330 m" and plain numbers.
                var digits = lower
                let suffix = String(digits.reversed().prefix { $0.isLetter || $0 == "%" }.reversed())
                digits.removeLast(suffix.count)
                digits = digits.trimmingCharacters(in: CharacterSet(charactersIn: " $€£¥"))
                guard let number = ValueParsing.decimalText(digits, groupsThousands: true).flatMap(Double.init) else {
                    continue
                }
                if suffix == "%" {
                    percents += 1
                } else if ["m", "mm", "meter", "meters", "metre", "metres", "ft", "feet"].contains(suffix) {
                    lengths += 1
                } else if !suffix.isEmpty {
                    guard WeightUnit(word: suffix) != nil else { continue }
                    weighted += 1
                }
                numbers.append(number)
            }
        }

        /// At least four in five of the values pass.
        func mostly(_ count: Int) -> Bool { !values.isEmpty && count * 5 >= values.count * 4 }

        /// Enough numbers to be a number column with a few slips in it.
        var isNumeric: Bool { !values.isEmpty && numbers.count * 2 >= values.count }

        /// Each number in grams, reading single digits as kilograms.
        var grams: [Double] { numbers.map { $0 <= 10 ? $0 * 1000 : $0 } }

        /// Reel weights written in grams.
        var looksLikeReels: Bool { isNumeric && numbers.allSatisfy { $0 >= 50 && $0 < 400 } }

        /// Every number is a size filament is actually sold in, read as grams or as kilograms.
        var looksLikeRollSizes: Bool {
            mostly(numbers.count)
                && numbers.allSatisfy { rollSizes.contains($0) || ($0 <= 10 && rollSizes.contains($0 * 1000)) }
        }

        /// Small whole numbers, the way spools are counted.
        var looksLikeCounts: Bool {
            mostly(numbers.count) && weighted == 0 && percents == 0
                && numbers.allSatisfy { $0 >= 0 && $0 <= 20 && $0 == $0.rounded() }
                && numbers.contains { $0 > 0 }
        }
    }

    // MARK: - Judging a column

    struct Verdict {
        var confidence: MatchConfidence = .unmapped
        var field: SpreadsheetField?
        var score: Double = 0
        var candidates: [SpreadsheetField] = []
        var reason: String?
    }

    private struct Column {
        let index: Int
        let header: String
        let profile: Profile
        var verdict = Verdict()
    }

    private static func isLengthHeader(_ header: String) -> Bool {
        let words = header.lowercased().split { !$0.isLetter }.map(String.init)
        return words.contains { ["m", "meter", "meters", "metre", "metres", "length", "ft", "feet"].contains($0) }
    }

    /// Fields where a wrong column changes how much stock or money is recorded.
    private static func isAccounting(_ field: SpreadsheetField) -> Bool {
        field.isWeight || field == .price || field == .quantity
    }

    private static let vagueSpellings: Set<String> = [
        "spool weight", "current weight", "current", "total weight", "full weight", "filament weight", "weight",
        "in stock",
    ]

    /// Headings that say "weight" and nothing about which one.
    private static let bareWeights: Set<String> = ["weight", "filament weight", "grams", "g", "kg", "amount"]

    /// What the other headings already account for.
    private struct Context {
        var hasEmptySpool: Bool
        var hasOriginal: Bool
        var hasAmount: Bool
    }

    private static func verdict(for column: Column, _ context: Context) -> Verdict {
        let profile = column.profile
        let normalized = SpreadsheetImporter.normalizedHeader(column.header)
        let spelled = tokens(normalized).joined(separator: " ")
        var guesses = headerGuess(column.header)
        let vague = vagueWeights[spelled] ?? vagueWeights[normalized]

        if (profile.mostly(profile.lengths) || isLengthHeader(column.header))
            && (guesses.isEmpty || guesses.contains { $0.field.isWeight } || vague != nil)
        {
            return Verdict(reason: "This looks like a length, which is not imported.")
        }

        // Headings that could be several weights, judged by the cells.
        let exactlyNamed = (guesses.first?.score ?? 0) >= 0.9 && !vagueSpellings.contains(spelled)
        if !exactlyNamed, let vague {
            guard profile.isNumeric else { return Verdict() }
            if vague.contains(.quantity) && profile.looksLikeCounts {
                return Verdict(
                    confidence: .ambiguous, candidates: [.quantity] + vague.filter { $0 != .quantity },
                    reason: "These could be a number of spools or an amount of filament.")
            }
            // "Spool weight" means the full roll to some people and the bare reel to others.
            if vague.contains(.emptyWeight) && context.hasOriginal && profile.looksLikeReels {
                return Verdict(
                    confidence: .suggested, field: .emptyWeight, score: 0.6,
                    reason: "The full spool has its own column, so these look like empty reels.")
            }
            // A bare "Weight" of 500, 750 or 1000 is just as likely what is left as the roll size, so it is
            // always asked. A heading that leans towards the full spool is settled by an amount elsewhere.
            if !bareWeights.contains(spelled) && profile.looksLikeRollSizes && vague.contains(.originalWeight) && !context.hasOriginal
                && context.hasAmount
            {
                return Verdict(
                    confidence: .suggested, field: .originalWeight, score: 0.6,
                    reason: "Every value is a standard roll size, so this looks like the full spool.")
            }
            return Verdict(
                confidence: .ambiguous, candidates: vague,
                reason: "“\(column.header)” does not say which weight this is.")
        }

        if guesses.isEmpty { return unnamed(column.header, profile) }

        // Values veto headings.
        guesses.removeAll { isAccounting($0.field) && !profile.values.isEmpty && !profile.isNumeric }
        guard let first = guesses.first else {
            return Verdict(reason: "The values in “\(column.header)” are not numbers, so it was left out.")
        }
        let tied = guesses.filter { $0.score == first.score }
        if tied.count > 1 {
            return Verdict(
                confidence: .ambiguous, candidates: tied.map(\.field),
                reason: "“\(column.header)” could be more than one of these.")
        }

        let field = first.field
        if field == .price && isRate(column.header) {
            return Verdict(reason: "A price per weight is not the price of a spool, so it was left out.")
        }
        var verdict = Verdict(confidence: first.score >= 0.75 ? .reliable : .suggested, field: field, score: first.score)
        if first.score < 0.75 { verdict.reason = "“\(column.header)” is close to a known heading." }
        if first.score == 0.75 && isAccounting(field) {
            verdict.confidence = .suggested
            verdict.reason = "Guessed from one word in “\(column.header)”."
        }

        if field == .originalWeight && !profile.numbers.isEmpty && !profile.looksLikeRollSizes {
            let explicit = ["original", "initial", "starting", "start"].contains { spelled.contains($0) }
            if !explicit {
                return Verdict(
                    confidence: .ambiguous, candidates: [.originalWeight, .remainingWeight, .grossWeight],
                    reason: "These are not standard roll sizes, so this may not be the full spool.")
            }
        }
        let header = column.header.lowercased()
        if (field == .remainingWeight || field == .usedWeight) && profile.looksLikeCounts
            && !header.contains("kg") && !header.contains("%") && !header.contains("gram") && !header.contains("(g)")
        {
            return Verdict(
                confidence: .ambiguous, candidates: [field, .quantity],
                reason: "Such small whole numbers could be spool counts or kilograms.")
        }
        if field == .emptyWeight && profile.numbers.contains(where: { $0 >= 500 }) {
            return Verdict(
                confidence: .ambiguous, candidates: [.emptyWeight, .grossWeight, .originalWeight],
                reason: "These are too heavy for an empty spool.")
        }
        // With no reel weight a scale reading cannot be turned into filament; the user should see that.
        if field == .grossWeight && !context.hasEmptySpool {
            verdict.confidence = .suggested
            verdict.reason = "A weight with the spool only counts when empty spool weights are given too."
        }
        return verdict
    }

    /// "USD / kg", "per kilogram", "$/100 g".
    private static func isRate(_ header: String) -> Bool {
        let compact = header.lowercased().filter { !$0.isWhitespace }
        return compact.range(
            of: #"(/|per)(100|1)?(kg|kilo|kilogram|g|gr|gram|lb|pound|oz|ounce|m|meter|metre)s?([^a-z]|$)"#,
            options: .regularExpression) != nil
    }

    /// A heading nothing matches. A column that looks like stock is asked about rather than dropped.
    private static func unnamed(_ header: String, _ profile: Profile) -> Verdict {
        if profile.looksLikeCounts && mentionsCounting(header) {
            return Verdict(
                confidence: .ambiguous, candidates: [.quantity],
                reason: "“\(header)” may be a number of spools.")
        }
        // Words that often head a column of what is left, or of how many, but too loosely to assume.
        let loose: [String: SpreadsheetField] = [
            "remainder": .remainingWeight, "balance": .remainingWeight, "number": .quantity,
        ]
        if let field = loose[header.lowercased().split { !$0.isLetter }.joined(separator: " ")], profile.isNumeric,
            field != .quantity || profile.looksLikeCounts
        {
            return Verdict(
                confidence: .ambiguous, candidates: [field],
                reason: "“\(header)” may matter. Say what it is, or leave it out.")
        }
        // Without a heading, bare numbers that are all roll sizes are probably weights too.
        let looksLikeWeights =
            !profile.values.isEmpty
            && (profile.mostly(profile.weighted)
                || header.isEmpty && profile.looksLikeRollSizes && profile.numbers.allSatisfy { $0 >= 100 })
        if looksLikeWeights {
            return Verdict(
                confidence: .ambiguous, candidates: [.originalWeight, .remainingWeight, .grossWeight, .usedWeight],
                reason: "These look like weights. Say which weight they are, or leave them out.")
        }
        return fromContents(profile)
    }

    /// A column with an unknown or missing heading. Only descriptive fields are ever suggested.
    private static func fromContents(_ profile: Profile) -> Verdict {
        guard profile.values.count >= 2 else { return Verdict() }
        let choices: [(Int, SpreadsheetField, String)] = [
            (profile.links, .productURL, "links"), (profile.hexes, .colorHex, "color codes"),
            (profile.brands, .manufacturer, "filament makers"), (profile.materials, .material, "materials"),
            (profile.colors, .colorName, "colors"),
        ]
        for (count, field, what) in choices where profile.mostly(count) {
            return Verdict(confidence: .suggested, field: field, score: 0.5, reason: "The cells look like \(what).")
        }
        return Verdict()
    }

    /// Each field goes to one column: the surest one. Equals that move stock are left for the user.
    private static func resolveConflicts(_ columns: inout [Column]) {
        let claims = Dictionary(grouping: columns.indices.filter { columns[$0].verdict.field != nil }) {
            columns[$0].verdict.field!
        }
        for (field, indices) in claims where indices.count > 1 {
            let top = indices.map { columns[$0].verdict.score }.max() ?? 0
            let winners = indices.filter { columns[$0].verdict.score == top }.sorted()
            let winner = winners.count == 1 || !isAccounting(field) ? winners[0] : nil
            for index in indices where index != winner {
                if winner == nil && winners.contains(index) {
                    columns[index].verdict = Verdict(
                        confidence: .ambiguous, candidates: [field],
                        reason: "More than one column could be \(field.title.lowercased()). Choose one.")
                } else {
                    columns[index].verdict = Verdict(reason: "Another column was used for \(field.title.lowercased()).")
                }
            }
        }
    }
}
