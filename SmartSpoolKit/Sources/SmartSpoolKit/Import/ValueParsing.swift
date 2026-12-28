import Foundation

/// Forgiving but unambiguous reading of hand-typed cells.
enum ValueParsing {
    /// Plain decimal text ("1234.5") from "1,234.5", "1.234,5", "12,5" or "1 000".
    /// `groupsThousands` decides what a lone "1,000" means.
    static func decimalText(_ text: String, groupsThousands: Bool) -> String? {
        var value = text.filter { !$0.isWhitespace && $0 != "'" && $0 != "\u{2019}" }
        var sign = ""
        if value.hasPrefix("-") || value.hasPrefix("\u{2212}") {
            sign = "-"
            value.removeFirst()
        } else if value.hasPrefix("+") {
            value.removeFirst()
        }
        guard !value.isEmpty, value.count <= 30,
            value.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." || $0 == "," })
        else { return nil }

        let commas = value.filter { $0 == "," }.count
        let dots = value.filter { $0 == "." }.count
        var decimalMark: Character?
        if commas > 0 && dots > 0 {
            decimalMark = value.last { $0 == "," || $0 == "." }
            guard value.filter({ $0 == decimalMark }).count == 1 else { return nil }
        } else if commas == 1 {
            let parts = value.split(separator: ",", omittingEmptySubsequences: false)
            let grouped = parts[1].count == 3 && (1...3).contains(parts[0].count) && parts[0] != "0"
            decimalMark = grouped && groupsThousands ? nil : ","
        } else if dots == 1 {
            decimalMark = "."
        }

        var whole = value[...]
        var fraction = Substring()
        if let decimalMark, let index = value.lastIndex(of: decimalMark) {
            whole = value[..<index]
            fraction = value[value.index(after: index)...]
        }
        // Whatever separators remain must group digits in threes.
        let groups = whole.split(omittingEmptySubsequences: false) { $0 == "," || $0 == "." }
        if groups.count > 1 {
            guard (1...3).contains(groups[0].count), groups.dropFirst().allSatisfy({ $0.count == 3 }) else {
                return nil
            }
        }
        let digits = groups.joined()
        guard !(digits.isEmpty && fraction.isEmpty) else { return nil }
        return sign + (digits.isEmpty ? "0" : digits) + (fraction.isEmpty ? "" : "." + fraction)
    }

    enum Weight {
        case grams(Double, unit: WeightUnit)
        case fraction(Double)
    }

    /// "1.250" in grams: nobody records a spool to a thousandth of a gram, so the dot groups thousands.
    static func isDotGrouped(_ text: String) -> Bool {
        let number = text.trimmingCharacters(in: CharacterSet(charactersIn: " gG"))
        let parts = number.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].count == 3, parts[0] != "0",
            parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) })
        else { return false }
        return parts[0].count == 1 || (parts[0].count == 2 && parts[1] == "000")
    }

    /// "1,000" or "12,500": a comma with exactly three digits after it, as thousands are written.
    static func isCommaGrouped(_ text: String) -> Bool {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ",", omittingEmptySubsequences: false)
        return parts.count == 2 && (1...3).contains(parts[0].count) && parts[0].first != "0" && parts[1].count == 3
            && parts.allSatisfy { $0.allSatisfy(\.isNumber) }
    }

    /// A comma that can only be a decimal mark, as in "0,75".
    static func hasDecimalComma(_ text: String) -> Bool {
        let number = String(text.filter { $0.isNumber || $0 == "," || $0 == "." })
        return number.filter { $0 == "," }.count == 1 && !number.contains(".") && number.last != ","
            && !isCommaGrouped(number)
    }

    static func weight(_ text: String, unit: WeightUnit) -> Weight? {
        var value = text.trimmingCharacters(in: .whitespaces).lowercased()
        if value.hasSuffix("%") {
            value.removeLast()
            guard let number = decimalText(value, groupsThousands: false).flatMap(Double.init) else { return nil }
            return .fraction(number / 100)
        }
        var unit = unit
        var suffix = String(value.reversed().prefix { $0.isLetter || $0 == "." }.reversed())
        if !suffix.isEmpty {
            value.removeLast(suffix.count)
            suffix.removeAll { $0 == "." }
            if !suffix.isEmpty {
                guard let named = WeightUnit(word: suffix) else { return nil }
                unit = named
            }
        }
        // "1.000 g" or "2.500 g" from a European sheet means kilograms' worth, not a couple of grams.
        if unit == .grams && isDotGrouped(value) { value.removeAll { $0 == "." || $0 == " " } }
        guard let number = decimalText(value, groupsThousands: unit == .grams).flatMap(Double.init), number.isFinite
        else { return nil }
        return .grams(number * unit.gramsPerUnit, unit: unit)
    }

    private static let symbols: [(String, String)] = [
        ("CA$", "CAD"), ("C$", "CAD"), ("AU$", "AUD"), ("A$", "AUD"), ("NZ$", "NZD"), ("US$", "USD"),
        ("€", "EUR"), ("£", "GBP"), ("¥", "JPY"), ("CHF", "CHF"), ("EUR", "EUR"), ("USD", "USD"),
        ("GBP", "GBP"), ("CAD", "CAD"), ("AUD", "AUD"), ("NZD", "NZD"), ("SEK", "SEK"), ("NOK", "NOK"),
        ("DKK", "DKK"), ("PLN", "PLN"), ("CZK", "CZK"), ("JPY", "JPY"), ("Kč", "CZK"), ("zł", "PLN"),
    ]

    /// An ISO code for "€", "eur", "$" and friends; `dollar` is what a bare "$" means.
    static func currency(_ text: String, dollar: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespaces)
        if value == "$" { return dollarCode(dollar) }
        if let match = symbols.first(where: { $0.0.caseInsensitiveCompare(value) == .orderedSame }) { return match.1 }
        let upper = value.uppercased()
        return upper.count == 3 && upper.allSatisfy({ $0.isASCII && $0.isLetter }) ? upper : nil
    }

    private static func dollarCode(_ preferred: String) -> String {
        ["USD", "CAD", "AUD", "NZD", "HKD", "SGD", "MXN"].contains(preferred) ? preferred : "USD"
    }

    static func price(_ text: String, dollar: String) -> (amount: Decimal, currency: String?)? {
        var value = text.trimmingCharacters(in: .whitespaces)
        var currency: String?
        for (symbol, code) in symbols {
            if let range = value.range(of: symbol, options: .caseInsensitive) {
                value.removeSubrange(range)
                currency = code
                break
            }
        }
        if value.contains("$") {
            value.removeAll { $0 == "$" }
            currency = currency ?? dollarCode(dollar)
        }
        if value.hasSuffix(",-") || value.hasSuffix(".-") { value.removeLast(2) }
        guard let plain = decimalText(value, groupsThousands: true),
            let amount = Decimal(string: plain, locale: Locale(identifier: "en_US_POSIX"))
        else { return nil }
        return (amount, currency)
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    private static let months = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
        "november", "december",
    ]

    /// ISO dates, numeric dates in the given order, or "5 Jan 2024" / "January 5, 2024".
    static func date(_ text: String, order: DateOrder) -> Date? {
        var parts = text.trimmingCharacters(in: .whitespaces)
            .split { " /.-,".contains($0) }.map(String.init)
        // Drop a trailing time of day.
        if parts.count > 3, parts[3].contains(":") { parts = Array(parts.prefix(3)) }
        if parts.count == 3, let tail = parts[2].split(separator: "T").first { parts[2] = String(tail) }
        guard parts.count == 3 else { return nil }

        func month(_ word: String) -> Int? {
            let lowered = word.lowercased()
            guard lowered.count >= 3 else { return nil }
            return months.firstIndex { $0.hasPrefix(lowered) || (lowered == "sept" && $0 == "september") }.map { $0 + 1 }
        }
        func number(_ word: String) -> Int? {
            word.count <= 4 && word.allSatisfy({ $0.isASCII && $0.isNumber }) ? Int(word) : nil
        }

        let year: Int
        let monthValue: Int
        let day: Int
        if parts[0].count == 4, let y = number(parts[0]), let m = number(parts[1]), let d = number(parts[2]) {
            (year, monthValue, day) = (y, m, d)
        } else {
            guard let last = number(parts[2]), parts[2].count == 2 || parts[2].count == 4 else { return nil }
            year = parts[2].count == 4 ? last : (last > 70 ? 1900 + last : 2000 + last)
            if let named = month(parts[0]), let d = number(parts[1]) {
                (monthValue, day) = (named, d)
            } else if let named = month(parts[1]), let d = number(parts[0]) {
                (monthValue, day) = (named, d)
            } else if let first = number(parts[0]), let second = number(parts[1]) {
                (monthValue, day) = order == .monthFirst ? (first, second) : (second, first)
            } else {
                return nil
            }
        }
        guard (1900...2200).contains(year), (1...12).contains(monthValue), (1...31).contains(day) else { return nil }
        let components = DateComponents(year: year, month: monthValue, day: day, hour: 12)
        let calendar = calendar
        guard let date = calendar.date(from: components), calendar.component(.day, from: date) == day else { return nil }
        return date
    }

    static func isoDay(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static let colors: [String: String] = [
        "black": "#1A1A1A", "white": "#F5F5F5", "grey": "#808080", "gray": "#808080", "silver": "#C0C0C0",
        "red": "#D32F2F", "orange": "#F57C00", "yellow": "#FBC02D", "green": "#388E3C", "blue": "#1976D2",
        "purple": "#7B1FA2", "violet": "#7F3FBF", "pink": "#EC407A", "brown": "#795548", "beige": "#D7C4A3",
        "gold": "#C9A227", "bronze": "#A97142", "copper": "#B87333", "cyan": "#00ACC1", "teal": "#00897B",
        "turquoise": "#26C6DA", "magenta": "#D81B60", "navy": "#1A2A5E", "lime": "#9CCC2C", "olive": "#808033",
        "maroon": "#800000", "ivory": "#FFFFF0", "cream": "#F6EFD6", "natural": "#E8E2D0", "clear": "#E6EEF2",
        "transparent": "#E6EEF2", "charcoal": "#36393D", "anthracite": "#383E42", "tan": "#D2B48C",
        "sand": "#C8B68E", "mint": "#98D8B8", "lavender": "#B39DDB", "coral": "#FF7F66", "crimson": "#B0122B",
        "wood": "#A0784A", "jet": "#1A1A1A", "marble": "#D9D9D6", "graphite": "#41424C",
    ]

    /// A swatch for a color name; the last recognisable word wins ("Galaxy Black").
    static func colorHex(named name: String) -> String {
        for word in name.lowercased().split(whereSeparator: { !$0.isLetter }).reversed() {
            if let hex = colors[String(word)] { return hex }
        }
        return "#808080"
    }

    static func normalizedHex(_ text: String) -> String? {
        var digits = text.trimmingCharacters(in: .whitespaces)[...]
        let marked = digits.hasPrefix("#")
        if marked { digits = digits.dropFirst() }
        guard digits.allSatisfy(\.isHexDigit) else { return nil }
        if digits.count == 3 && marked { return "#" + digits.map { "\($0)\($0)" }.joined().uppercased() }
        return digits.count == 6 ? "#" + digits.uppercased() : nil
    }
}
