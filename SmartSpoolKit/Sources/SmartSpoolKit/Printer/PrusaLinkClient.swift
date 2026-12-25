import Foundation

/// Read-only PrusaLink access: it only ever sends HTTP GET.
public final class PrusaLinkClient: PrinterClient {
    private let base: URL
    private let apiKey: String?
    private let session: URLSession

    public init(printer: Printer, secret: String, timeout: TimeInterval = 6) throws {
        base = try Self.baseURL(printer.host)
        let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty, !secret.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
        else { throw PrinterError.missingSecret }

        var credential: URLCredential?
        switch printer.authentication {
        case .apiKey:
            apiKey = secret
        case .password:
            apiKey = nil
            let user = printer.username.trimmingCharacters(in: .whitespaces)
            credential = URLCredential(user: user.isEmpty ? "maker" : user, password: secret, persistence: .none)
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.connectionProxyDictionary = [:]
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 2
        session = URLSession(
            configuration: configuration, delegate: Delegate(base: base, credential: credential), delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }

    static func baseURL(_ host: String) throws -> URL {
        var text = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { throw PrinterError.invalidAddress }
        if !text.contains("://") { text = "http://" + text }
        guard var parts = URLComponents(string: text),
            let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let name = parts.host, !name.isEmpty,
            parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
            parts.path.isEmpty || parts.path == "/",
            parts.port.map({ (1...65_535).contains($0) }) ?? true
        else { throw PrinterError.invalidAddress }
        parts.path = ""
        guard let url = parts.url else { throw PrinterError.invalidAddress }
        return url
    }

    // MARK: - Requests

    /// Used to test a connection.
    public func info() async throws -> PrinterInfo {
        guard let version: VersionReply = try await get("api/version", missing: .notPrusaLink) else {
            throw PrinterError.notPrusaLink
        }
        guard version.api != nil, version.text?.lowercased().contains("prusa") == true else {
            throw PrinterError.notPrusaLink
        }
        guard let info: InfoReply = try await get("api/v1/info", missing: .unsupportedFirmware) else {
            throw PrinterError.notPrusaLink
        }
        return PrinterInfo(
            firmware: version.firmware, model: version.model, serial: info.serial, apiVersion: version.api)
    }

    public func status() async throws -> PrinterStatus {
        guard let reply: StatusReply = try await get("api/v1/status", missing: .unsupportedFirmware) else {
            throw PrinterError.notPrusaLink
        }
        var status = PrinterStatus(
            state: PrinterState(rawValue: reply.printer.state.lowercased()) ?? .unknown,
            jobID: Self.integer(reply.job?.id),
            progress: Self.fraction(reply.job?.progress),
            timeRemaining: Self.integer(reply.job?.time_remaining),
            timePrinting: Self.integer(reply.job?.time_printing))

        let active = [PrinterState.printing, .paused, .attention].contains(status.state)
        guard reply.job != nil || active else { return status }
        do {
            // 204 (no job) is normal, for example right after a print ends.
            if let job: JobReply = try await get("api/v1/job", missing: .unsupportedFirmware) {
                let id = Self.integer(job.id)
                if status.jobID == nil || id == nil || status.jobID == id {
                    status.jobID = status.jobID ?? id
                    status.fileName = job.file?.display_name ?? job.file?.name
                    status.progress = status.progress ?? Self.fraction(job.progress)
                }
            }
        } catch PrinterError.unauthorized {
            throw PrinterError.unauthorized
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // The status alone is still useful.
        }
        return status
    }

    private static func integer(_ value: Double?) -> Int? {
        guard let value, value.isFinite, value >= 0, value <= 1e12 else { return nil }
        return Int(value)
    }

    private static func fraction(_ percent: Double?) -> Double? {
        guard let percent, percent.isFinite else { return nil }
        return min(max(percent / 100, 0), 1)
    }

    /// `nil` for 204 No Content.
    private func get<T: Decodable>(_ path: String, missing: PrinterError) async throws -> T? {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let apiKey { request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key") }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .userAuthenticationRequired, .userCancelledAuthentication: throw PrinterError.unauthorized
            case .badServerResponse, .cannotParseResponse: throw PrinterError.notPrusaLink
            default: throw PrinterError.unreachable
            }
        }
        guard let http = response as? HTTPURLResponse else { throw PrinterError.notPrusaLink }
        switch http.statusCode {
        case 200:
            guard data.count <= 1 << 20, let value = try? JSONDecoder().decode(T.self, from: data) else {
                throw PrinterError.notPrusaLink
            }
            return value
        case 204: return nil
        case 401, 403: throw PrinterError.unauthorized
        case 404: throw missing
        default: throw PrinterError.badResponse(http.statusCode)
        }
    }

    // MARK: - Wire format

    private struct VersionReply: Decodable {
        var api: String?
        var text: String?
        var firmware: String?
        var model: String?
    }

    private struct InfoReply: Decodable {
        var serial: String?
    }

    private struct StatusReply: Decodable {
        struct Device: Decodable { var state: String }
        struct Job: Decodable {
            var id: Double?
            var progress: Double?
            var time_remaining: Double?
            var time_printing: Double?
        }
        var printer: Device
        var job: Job?
    }

    private struct JobReply: Decodable {
        struct File: Decodable {
            var name: String?
            var display_name: String?
        }
        var id: Double?
        var progress: Double?
        var file: File?
    }

    // MARK: - Authentication and redirects

    private final class Delegate: NSObject, URLSessionTaskDelegate, Sendable {
        private let base: URL
        private let credential: URLCredential?

        init(base: URL, credential: URLCredential?) {
            self.base = base
            self.credential = credential
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            let method = challenge.protectionSpace.authenticationMethod
            if method == NSURLAuthenticationMethodServerTrust {
                completionHandler(.performDefaultHandling, nil)
            } else if method == NSURLAuthenticationMethodHTTPDigest, let credential,
                challenge.previousFailureCount == 0, isPrinter(challenge.protectionSpace.host)
            {
                completionHandler(.useCredential, credential)
            } else {
                // Never Basic (cleartext) and never a second try; the 401 reaches the caller.
                completionHandler(.performDefaultHandling, nil)
            }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            let target = request.url
            let same =
                target?.scheme?.lowercased() == base.scheme?.lowercased() && target?.port == base.port
                && isPrinter(target?.host ?? "") && request.httpMethod == "GET"
            completionHandler(same ? request : nil)
        }

        private func isPrinter(_ host: String) -> Bool {
            let expected = (base.host ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            return host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                .caseInsensitiveCompare(expected) == .orderedSame
        }
    }
}
