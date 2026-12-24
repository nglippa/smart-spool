import Foundation

/// Raw key/value pairs gathered from either G-code flavour, before interpretation.
struct SliceFields {
    var slicerName: String?
    var slicerVersion: String?
    var slicedAt: Date?
    /// Results of slicing: filament used, cost, time.
    var stats: [String: String] = [:]
    /// The slicer's settings.
    var config: [String: String] = [:]
    var warnings: [String] = []

    func metadata() -> SliceMetadata {
        var warnings = warnings
        var unreadableNumbers = false

        func numbers(_ text: String?) -> [Double?] {
            guard let text, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
            return text.split(separator: ",", omittingEmptySubsequences: false).prefix(Self.maximumTools).map {
                let token = $0.trimmingCharacters(in: .whitespaces)
                guard let value = Double(token), value.isFinite, value >= 0, value <= 1e9 else {
                    unreadableNumbers = true
                    return nil
                }
                return value
            }
        }
        func element<T>(_ array: [T?], _ index: Int) -> T? {
            index < array.count ? array[index] : nil
        }
        func total(_ key: String) -> Double? {
            guard let text = stats[key], let value = Double(text), value.isFinite, value > 0, value <= 1e9
            else { return nil }
            return value
        }

        var millimetres = numbers(stats["filament used [mm]"])
        var volumes = numbers(stats["filament used [cm3]"])
        var weights = numbers(stats["filament used [g]"])
        var unnumberedSlots = false
        if millimetres.isEmpty && volumes.isEmpty && weights.isEmpty {
            millimetres = numbers(stats["total filament length [mm]"])
            volumes = numbers(stats["total filament volume [cm^3]"])
            weights = numbers(stats["total filament weight [g]"])
            unnumberedSlots = max(millimetres.count, volumes.count, weights.count) > 1
        }

        let densities = numbers(config["filament_density"])
        let diameters = numbers(config["filament_diameter"])
        let costs = numbers(stats["filament cost"])
        let materials = Self.strings(config["filament_type"])
        let profiles = Self.strings(config["filament_settings_id"])
        let colours = Self.strings(config["filament_colour"])
        let extruderColours = Self.strings(config["extruder_colour"])
        let nozzles = numbers(config["temperature"] ?? config["nozzle_temperature"])
        let beds = numbers(config["bed_temperature"] ?? config[orcaBedKey])

        var tools: [ToolUsage] = []
        var calculated: [Int] = []
        var unknown: [Int] = []
        for index in 0..<max(millimetres.count, volumes.count, weights.count) {
            let length = element(millimetres, index)
            let volume = element(volumes, index)
            let weight = element(weights, index)
            let used = [length, volume, weight].contains { ($0 ?? 0) > 0 }
            let damaged = [millimetres, volumes, weights].allSatisfy { element($0, index) == nil }
            guard used || damaged else { continue }

            var grams: Double?
            if let weight, weight > 0 {
                grams = weight
            } else if let density = element(densities, index), density > 0, density < 30 {
                var cubic = volume.flatMap { $0 > 0 ? $0 : nil }
                if cubic == nil, let length, length > 0, let diameter = element(diameters, index),
                    diameter > 0, diameter < 10
                {
                    cubic = length * .pi * (diameter / 2) * (diameter / 2) / 1000
                }
                if let cubic {
                    grams = cubic * density
                    calculated.append(index)
                }
            }
            if let value = grams, value > Self.maximumGrams {
                grams = nil
                unreadableNumbers = true
            }
            if grams == nil { unknown.append(index) }

            let nozzle = element(nozzles, index).flatMap { $0 > 0 && $0 < 1000 ? Int($0) : nil }
            let bed = element(beds, index).flatMap { $0 > 0 && $0 < 1000 ? Int($0) : nil }
            tools.append(
                ToolUsage(
                    tool: index, grams: grams.map { Grams($0) }, lengthMM: length, volumeCM3: volume,
                    material: Self.nonEmpty(materials, index), profile: Self.nonEmpty(profiles, index),
                    colorHex: Self.hex(Self.nonEmpty(colours, index))
                        ?? Self.hex(Self.nonEmpty(extruderColours, index)),
                    nozzleTemperature: nozzle, bedTemperature: bed, cost: element(costs, index)))
        }

        // The overall total is only usable when exactly one extruder can account for it.
        if let overall = total("total filament used [g]"), overall <= Self.maximumGrams {
            if tools.isEmpty && millimetres.isEmpty && volumes.isEmpty && weights.isEmpty {
                tools = [
                    ToolUsage(
                        tool: 0, grams: Grams(overall), material: Self.nonEmpty(materials, 0),
                        profile: Self.nonEmpty(profiles, 0), colorHex: Self.hex(Self.nonEmpty(colours, 0)))
                ]
            } else if tools.count == 1 && tools[0].grams == nil {
                tools[0].grams = Grams(overall)
                unknown = []
            }
        }

        for index in calculated {
            warnings.append(
                "The file gave no weight for extruder \(index + 1), so it was calculated from the filament "
                    + "length and density.")
        }
        for index in unknown {
            warnings.append(
                "The file does not say how many grams extruder \(index + 1) uses. Enter the amount when you "
                    + "record the print.")
        }
        if unreadableNumbers {
            warnings.append("Some numbers in this file could not be read. Check the filament amounts.")
        }
        if unnumberedSlots && !tools.isEmpty {
            warnings.append(
                "This file lists filament amounts without slot numbers. Check which spool goes with each amount.")
        }
        if tools.isEmpty {
            warnings.append(
                slicerName == nil
                    ? "This file has no slicer information, so its filament use is unknown. Enter the amounts "
                        + "when you record the print."
                    : "The filament amounts are missing from this file. It may be incomplete; check it in your "
                        + "slicer or enter the amounts by hand.")
        }

        let time = [
            "estimated printing time (normal mode)", "estimated printing time", "total estimated time",
            "estimated printing time (silent mode)",
        ].lazy.compactMap { stats[$0].flatMap(Self.duration) }.first

        let perToolCost = tools.compactMap(\.cost).reduce(0, +)
        let model = Self.strings(config["printer_model"]).first ?? ""
        var metadata = SliceMetadata(
            slicerName: slicerName, slicerVersion: slicerVersion, printerModel: model.isEmpty ? nil : model,
            estimatedSeconds: time, tools: tools,
            totalCost: total("total filament cost") ?? (perToolCost > 0 ? perToolCost : nil),
            warnings: warnings)
        metadata.slicedAt = slicedAt
        return metadata
    }

    /// Orca and Bambu keep one bed temperature list per plate type.
    private var orcaBedKey: String {
        let plate = (config["curr_bed_type"] ?? "").lowercased()
        if plate.contains("textured") { return "textured_plate_temp" }
        if plate.contains("cool") { return "cool_plate_temp" }
        if plate.contains("engineering") { return "eng_plate_temp" }
        return "hot_plate_temp"
    }

    private static let maximumTools = 64
    private static let maximumGrams = 100_000.0

    private static func nonEmpty(_ array: [String], _ index: Int) -> String? {
        guard index < array.count, !array[index].isEmpty else { return nil }
        return array[index]
    }

    private static func hex(_ text: String?) -> String? {
        guard let text, text.hasPrefix("#") else { return nil }
        let digits = text.dropFirst()
        guard digits.count == 6 || digits.count == 8, digits.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + digits.prefix(6).uppercased()
    }

    /// PrusaSlicer's string lists: `;` separated, optionally `"` quoted with `\` escapes.
    static func strings(_ text: String?) -> [String] {
        guard let text, !text.isEmpty else { return [] }
        var result: [String] = []
        var current = ""
        var quoted = false
        var escaped = false
        var atStart = true
        for character in text {
            if escaped {
                current.append(character == "n" ? "\n" : character == "r" ? "\r" : character)
                escaped = false
            } else if quoted {
                if character == "\\" { escaped = true } else if character == "\"" { quoted = false } else {
                    current.append(character)
                }
            } else if character == ";" {
                result.append(current.trimmingCharacters(in: .whitespaces))
                if result.count == maximumTools { return result }
                current = ""
                atStart = true
                continue
            } else if character == "\"" && atStart {
                quoted = true
            } else {
                current.append(character)
            }
            if character != " " { atStart = false }
        }
        result.append(current.trimmingCharacters(in: .whitespaces))
        return result
    }

    /// "1d 2h 3m 4s" to seconds.
    static func duration(_ text: String) -> Int? {
        var seconds = 0
        let tokens = text.split(whereSeparator: \.isWhitespace)
        guard !tokens.isEmpty, tokens.count <= 4 else { return nil }
        for token in tokens {
            let scale: Int
            switch token.last {
            case "d": scale = 86_400
            case "h": scale = 3_600
            case "m": scale = 60
            case "s": scale = 1
            default: return nil
            }
            guard let value = Int(token.dropLast()), value >= 0, value <= 10_000_000 else { return nil }
            seconds += value * scale
        }
        return seconds
    }
}
