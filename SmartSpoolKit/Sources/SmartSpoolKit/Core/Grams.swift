import Foundation

/// Canonical filament weight. The unit is grams; storage is fixed-point milligrams so that
/// summing thousands of ledger entries never drifts the way binary floating point would.
public struct Grams: Hashable, Comparable, Codable, Sendable, AdditiveArithmetic {
    public var milligrams: Int64

    public init(milligrams: Int64) { self.milligrams = milligrams }

    /// Non-finite input becomes zero; magnitudes are clamped to 1,000 tonnes.
    public init(_ grams: Double) {
        guard grams.isFinite else {
            milligrams = 0
            return
        }
        milligrams = Int64((min(max(grams, -1e9), 1e9) * 1000).rounded())
    }

    public var value: Double { Double(milligrams) / 1000 }

    public static let zero = Grams(milligrams: 0)
    public static func + (lhs: Grams, rhs: Grams) -> Grams { Grams(milligrams: lhs.milligrams + rhs.milligrams) }
    public static func - (lhs: Grams, rhs: Grams) -> Grams { Grams(milligrams: lhs.milligrams - rhs.milligrams) }
    public static prefix func - (value: Grams) -> Grams { Grams(milligrams: -value.milligrams) }
    public static func < (lhs: Grams, rhs: Grams) -> Bool { lhs.milligrams < rhs.milligrams }

    public init(from decoder: any Decoder) throws {
        milligrams = try decoder.singleValueContainer().decode(Int64.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(milligrams)
    }

    /// "1.25 kg", "742 g", "3.4 g"
    public var formatted: String {
        if abs(milligrams) >= 1_000_000 {
            return (value / 1000).formatted(.number.precision(.fractionLength(0...2))) + " kg"
        }
        let digits = abs(value) < 10 ? 1 : 0
        return value.formatted(.number.precision(.fractionLength(0...digits))) + " g"
    }
}

extension Sequence where Element == Grams {
    public func total() -> Grams { reduce(.zero, +) }
}
