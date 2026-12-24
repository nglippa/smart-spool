import XCTest

/// Drives `scripts/mock-prusalink.py`. The test runner is sandboxed and cannot listen itself,
/// so `scripts/test.sh` starts the server.
struct MockPrusaLink {
    let address: String

    init() throws {
        guard let address = ProcessInfo.processInfo.environment["SMARTSPOOL_MOCK"] else {
            throw XCTSkip("Mock printer not running. Use scripts/test.sh.")
        }
        self.address = address
    }

    /// Returns the HTTP methods the app has used; skips the test if the server is not running.
    @discardableResult
    func control(_ command: String) async throws -> [String] {
        let url = try XCTUnwrap(URL(string: "http://\(address)/control/\(command)"))
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            return try JSONDecoder().decode([String].self, from: data)
        } catch {
            throw XCTSkip("Mock printer not running. Use scripts/test.sh. (\(error.localizedDescription))")
        }
    }
}
