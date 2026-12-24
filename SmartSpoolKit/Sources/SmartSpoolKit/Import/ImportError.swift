import Foundation

/// A file that could not be imported, explained in words a non-technical user understands.
public struct ImportError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
