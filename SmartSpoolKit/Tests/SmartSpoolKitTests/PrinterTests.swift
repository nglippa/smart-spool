import CryptoKit
import Foundation
import Network
import Testing
@testable import SmartSpoolKit

/// A tiny PrusaLink stand-in on 127.0.0.1.
private final class MockPrinter: @unchecked Sendable {
    enum Scheme { case digest, apiKey, basic }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "mock-printer")
    private var listener: NWListener?
    private var routes: [String: (Int, String)] = [:]
    private var interrupted = false
    private var requests: [(line: String, headers: [String: String])] = []
    let scheme: Scheme
    let secret = "s3cret"
    private(set) var port: UInt16 = 0

    init(_ scheme: Scheme) async throws {
        self.scheme = scheme
        routes = [
            "/api/version": (200, #"{"api":"2.0.0","server":"2.1.2","text":"PrusaLink","firmware":"6.1.3"}"#),
            "/api/v1/info": (200, #"{"serial":"SN123","hostname":"mock"}"#),
            "/api/v1/status": (200, #"{"printer":{"state":"IDLE"}}"#),
            "/api/v1/job": (204, ""),
        ]
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: continuation.resume()
                case .failed(let error): continuation.resume(throwing: error)
                default: return
                }
                listener.stateUpdateHandler = nil
            }
            listener.start(queue: queue)
        }
        port = listener.port!.rawValue
    }

    func stop() { listener?.cancel() }
    func set(_ path: String, _ status: Int, _ body: String) { lock.withLock { routes[path] = (status, body) } }
    func setInterrupted(_ value: Bool) { lock.withLock { interrupted = value } }
    var received: [(line: String, headers: [String: String])] { lock.withLock { requests } }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, Data())
    }

    private func receive(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self else { return }
            let buffer = buffer + (data ?? Data())
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(connection, String(decoding: buffer[..<end.lowerBound], as: UTF8.self))
            } else if done || error != nil {
                connection.cancel()
            } else {
                self.receive(connection, buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, _ head: String) {
        var lines = head.components(separatedBy: "\r\n")
        let line = lines.removeFirst()
        var headers: [String: String] = [:]
        for header in lines {
            guard let colon = header.firstIndex(of: ":") else { continue }
            headers[header[..<colon].lowercased()] = header[header.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let (down, route) = lock.withLock {
            requests.append((line, headers))
            return (interrupted, routes[path] ?? (404, ""))
        }
        if down { return connection.cancel() }

        var (status, body) = route
        var extra = ""
        if !authorized(headers, path: path) {
            (status, body) = (401, "")
            switch scheme {
            case .digest, .apiKey:
                extra = "WWW-Authenticate: Digest realm=\"Printer API\", nonce=\"abc123\", qop=\"auth\"\r\n"
            case .basic: extra = "WWW-Authenticate: Basic realm=\"Printer API\"\r\n"
            }
        }
        let response =
            "HTTP/1.1 \(status) X\r\n\(extra)Content-Type: application/json\r\n"
            + (status == 204 ? "" : "Content-Length: \(body.utf8.count)\r\n") + "Connection: close\r\n\r\n" + body
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private func authorized(_ headers: [String: String], path: String) -> Bool {
        switch scheme {
        case .apiKey: return headers["x-api-key"] == secret
        case .basic: return false
        case .digest:
            guard let value = headers["authorization"], value.hasPrefix("Digest ") else { return false }
            var fields: [String: String] = [:]
            for part in value.dropFirst(7).split(separator: ",") {
                let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if pair.count == 2 { fields[pair[0]] = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            }
            func md5(_ text: String) -> String {
                Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
            }
            let first = md5("maker:Printer API:\(secret)")
            let second = md5("GET:\(fields["uri"] ?? "")")
            let expected = md5(
                "\(first):abc123:\(fields["nc"] ?? ""):\(fields["cnonce"] ?? ""):auth:\(second)")
            return fields["username"] == "maker" && fields["uri"] == path && fields["response"] == expected
        }
    }

    func client(_ authentication: PrinterAuthentication, secret: String? = nil) throws -> PrusaLinkClient {
        try PrusaLinkClient(
            printer: Printer(name: "Mock", host: "127.0.0.1:\(port)", authentication: authentication),
            secret: secret ?? self.secret, timeout: 3)
    }
}

private func expectError(_ expected: PrinterError, _ work: () async throws -> Void) async {
    do {
        try await work()
        Issue.record("Expected \(expected)")
    } catch {
        #expect(error as? PrinterError == expected, "\(error)")
    }
}

@Suite(.serialized) struct PrusaLinkTests {
    @Test func digestLoginAndStatus() async throws {
        let printer = try await MockPrinter(.digest)
        defer { printer.stop() }
        let client = try printer.client(.password)
        let info = try await client.info()
        #expect(info == PrinterInfo(firmware: "6.1.3", model: nil, serial: "SN123", apiVersion: "2.0.0"))
        #expect(try await client.status() == PrinterStatus(state: .idle))

        printer.set(
            "/api/v1/status", 200,
            #"{"job":{"id":42,"progress":41.0,"time_remaining":520,"time_printing":100},"printer":{"state":"PRINTING"}}"#)
        printer.set("/api/v1/job", 200, #"{"id":42,"file":{"name":"SPICE~1.GCO","display_name":"Spice.bgcode"}}"#)
        let status = try await client.status()
        #expect(
            status
                == PrinterStatus(
                    state: .printing, jobID: 42, progress: 0.41, timeRemaining: 520, timePrinting: 100,
                    fileName: "Spice.bgcode"))
        #expect(printer.received.allSatisfy { $0.line.hasPrefix("GET ") })
        #expect(printer.received.allSatisfy { !($0.headers["authorization"] ?? "").hasPrefix("Basic") })
    }

    @Test func wrongPasswordIsTriedOnce() async throws {
        let printer = try await MockPrinter(.digest)
        defer { printer.stop() }
        let client = try printer.client(.password, secret: "wrong")
        await expectError(.unauthorized) { _ = try await client.status() }
        // The password is offered exactly once.
        #expect(printer.received.count { $0.headers["authorization"] != nil } == 1)
    }

    @Test func neverSendsBasicCredentials() async throws {
        let printer = try await MockPrinter(.basic)
        defer { printer.stop() }
        let client = try printer.client(.password)
        await expectError(.unauthorized) { _ = try await client.status() }
        #expect(printer.received.allSatisfy { $0.headers["authorization"] == nil })
    }

    @Test func apiKey() async throws {
        let printer = try await MockPrinter(.apiKey)
        defer { printer.stop() }
        #expect(try await printer.client(.apiKey).status().state == .idle)
        let wrong = try printer.client(.apiKey, secret: "nope")
        await expectError(.unauthorized) { _ = try await wrong.info() }
    }

    @Test func otherServersAreNotMistakenForPrinters() async throws {
        let printer = try await MockPrinter(.apiKey)
        defer { printer.stop() }
        let client = try printer.client(.apiKey)
        printer.set("/api/version", 200, "<html>router</html>")
        await expectError(.notPrusaLink) { _ = try await client.info() }
        printer.set("/api/version", 200, #"{"api":"0.1","text":"OctoPrint 1.10"}"#)
        await expectError(.notPrusaLink) { _ = try await client.info() }
        printer.set("/api/v1/status", 500, "")
        await expectError(.badResponse(500)) { _ = try await client.status() }
    }

    @Test func offlineThenRecovered() async throws {
        let closed = try await MockPrinter(.apiKey)
        let offline = try closed.client(.apiKey)
        closed.stop()
        try await Task.sleep(for: .milliseconds(100))
        await expectError(.unreachable) { _ = try await offline.status() }

        let printer = try await MockPrinter(.apiKey)
        defer { printer.stop() }
        let client = try printer.client(.apiKey)
        _ = try await client.status()
        printer.setInterrupted(true)
        await expectError(.unreachable) { _ = try await client.status() }
        printer.setInterrupted(false)
        #expect(try await client.status().state == .idle)
    }

    @Test(arguments: ["192.168.1.5", "printer.local", "http://host:8080", "https://host/", "[fe80::1]:80"])
    func acceptedAddresses(address: String) throws {
        _ = try PrusaLinkClient.baseURL(address)
    }

    @Test(arguments: ["", "ftp://host", "http://user:pw@host", "user@host", "ho st", "host:99999", "http://", "host/path"])
    func rejectedAddresses(address: String) {
        #expect(throws: PrinterError.invalidAddress) { try PrusaLinkClient.baseURL(address) }
    }
}

@Suite struct PrintObserverTests {
    private func status(_ state: PrinterState, _ id: Int? = nil, _ file: String? = nil) -> PrinterStatus {
        PrinterStatus(state: state, jobID: id, fileName: file)
    }

    private func events(_ statuses: [PrinterStatus]) -> [PrinterEvent] {
        var observer = PrintObserver()
        return statuses.compactMap { observer.observe($0) }
    }

    @Test func normalPrintFinishesOnce() {
        #expect(
            events([
                status(.idle), status(.printing, 1, "a"), status(.paused, 1), status(.busy), status(.printing, 1),
                status(.finished), status(.finished), status(.idle),
            ]) == [.started(jobID: 1, fileName: "a"), .finished(jobID: 1, fileName: "a")])
    }

    @Test func stoppedAndFailed() {
        #expect(
            events([status(.printing, 1), status(.stopped), status(.idle), status(.printing, 2), status(.error)])
                == [
                    .started(jobID: 1, fileName: nil), .stopped(jobID: 1, fileName: nil),
                    .started(jobID: 2, fileName: nil), .failed(jobID: 2, fileName: nil),
                ])
    }

    @Test func idleWithoutAnOutcomeIsNeverCalledFinished() {
        #expect(
            events([status(.printing, 1), status(.ready), status(.finished), status(.idle)])
                == [.started(jobID: 1, fileName: nil), .ambiguous(jobID: 1, fileName: nil)])
    }

    @Test func newJobReportsTheOldOneAsUnclear() {
        #expect(
            events([status(.printing, 1), status(.printing, 2), status(.printing, 2), status(.finished)]) == [
                .started(jobID: 1, fileName: nil), .ambiguous(jobID: 1, fileName: nil),
                .started(jobID: 2, fileName: nil), .finished(jobID: 2, fileName: nil),
            ])
    }

    @Test func unseenJobsClaimNothing() {
        #expect(events([status(.finished, 9), status(.finished), status(.idle)]).isEmpty)
        #expect(events([status(.busy), status(.idle)]).isEmpty)
    }

    @Test func memorySurvivesARestartAndAGap() throws {
        var observer = PrintObserver()
        _ = observer.observe(status(.printing, 7, "x"))
        var restored = try JSONDecoder().decode(PrintObserver.self, from: JSONEncoder().encode(observer))
        #expect(restored.observe(status(.unknown)) == nil)
        #expect(restored.observe(status(.finished)) == .finished(jobID: 7, fileName: "x"))
    }
}

@Suite struct KeychainTests {
    @Test func setGetDelete() throws {
        let id = UUID()
        do {
            try Keychain.setSecret("first", for: id)
        } catch {
            return  // No usable Keychain in this environment.
        }
        defer { try? Keychain.removeSecret(for: id) }
        try Keychain.setSecret("second", for: id)
        #expect(try Keychain.secret(for: id) == "second")
        try Keychain.removeSecret(for: id)
        #expect(try Keychain.secret(for: id) == nil)
        try Keychain.removeSecret(for: id)
    }
}
