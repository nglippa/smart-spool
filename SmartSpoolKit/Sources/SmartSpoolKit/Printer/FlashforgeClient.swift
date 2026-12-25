import Foundation

/// Read-only access to the local API of the Flashforge Adventurer 5M family.
///
/// The printer serves its status in reply to a POST. The same port also accepts commands on other paths;
/// this client only ever requests `/detail`, so it cannot start, pause, stop or change anything.
/// The protocol is plain HTTP, so the check code crosses the local network unencrypted.
public final class FlashforgeClient: PrinterClient {
    static let port = 8898
    private static let replyLimit = 1 << 20

    private let url: URL
    private let body: Data
    private let session: URLSession

    public init(printer: Printer, secret: String, timeout: TimeInterval = 6) throws {
        let base = try PrusaLinkClient.baseURL(printer.host)
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false), parts.scheme == "http"
        else { throw PrinterError.invalidAddress }
        parts.port = parts.port ?? Self.port
        parts.path = "/detail"
        guard let url = parts.url else { throw PrinterError.invalidAddress }
        self.url = url

        let serial = (printer.serialNumber ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !serial.isEmpty else { throw PrinterError.missingSerialNumber }
        let code = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { throw PrinterError.missingCheckCode }
        body = try JSONSerialization.data(withJSONObject: ["serialNumber": serial, "checkCode": code])

        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.connectionProxyDictionary = [:]
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 2
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }

    public func info() async throws -> PrinterInfo {
        let detail = try await detail()
        return PrinterInfo(
            firmware: Self.text(detail["firmwareVersion"]), model: Self.text(detail["model"] ?? detail["name"]))
    }

    public func status() async throws -> PrinterStatus {
        Self.status(from: try await detail())
    }

    // MARK: - Reading the reply

    /// Every field is read on its own, so a firmware update that changes one cannot blank the rest.
    static func status(from detail: [String: Any]) -> PrinterStatus {
        let state = state(text(detail["status"]) ?? "")
        let running = state == .printing || state == .paused
        let remaining = integer(detail["estimatedTime"]).flatMap { $0 > 0 ? $0 : nil }
        return PrinterStatus(
            state: state,
            progress: number(detail["printProgress"]).map { min($0, 1) },
            timeRemaining: running ? remaining : nil,
            timePrinting: integer(detail["printDuration"]),
            fileName: text(detail["printFileName"]),
            estimatedGrams: number(detail["estimatedRightWeight"]).flatMap { $0 > 0 && $0 <= 100_000 ? $0 : nil },
            layer: integer(detail["printLayer"]))
    }

    static func state(_ text: String) -> PrinterState {
        switch text.lowercased() {
        case "ready": .ready
        case "printing": .printing
        case "pause", "paused", "pausing": .paused
        case "completed": .finished
        case "cancel", "canceled", "cancelled": .stopped
        case "error": .error
        case "busy", "heating", "calibrate_doing", "canceling", "downloading", "loading", "cloud_slicing", "sending",
            "unzipping":
            .busy
        default: .unknown
        }
    }

    /// A finite, non-negative number, whether the firmware sent it as a number or as text.
    private static func number(_ value: Any?) -> Double? {
        let number: Double? =
            switch value {
            case let value as NSNumber: value.doubleValue
            case let value as String: Double(value)
            default: nil
            }
        guard let number, number.isFinite, number >= 0, number <= 1e12 else { return nil }
        return number
    }

    private static func integer(_ value: Any?) -> Int? {
        number(value).map { Int($0) }
    }

    private static func text(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(255))
    }

    private func detail() async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .badServerResponse, .cannotParseResponse: throw PrinterError.notFlashforge
            default: throw PrinterError.unreachable
            }
        }
        guard let http = response as? HTTPURLResponse else { throw PrinterError.notFlashforge }
        guard http.statusCode == 200 else { throw PrinterError.badResponse(http.statusCode) }
        guard data.count <= Self.replyLimit,
            let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let code = (reply["code"] as? NSNumber)?.intValue
        else { throw PrinterError.notFlashforge }
        switch code {
        case 0: break
        case 1: throw PrinterError.wrongSerialOrCheckCode
        case -2: throw PrinterError.lanModeOff
        default: throw PrinterError.badResponse(code)
        }
        guard let detail = reply["detail"] as? [String: Any], detail["status"] is String else {
            throw PrinterError.notFlashforge
        }
        return detail
    }

    /// The request body carries the check code, so it must never follow the printer elsewhere.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
