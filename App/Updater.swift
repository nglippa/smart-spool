import Combine
import Observation
import Sparkle
import SwiftUI

/// In-app updates through Sparkle. The updater is left unstarted, with no network and no prompts,
/// unless `mayStart` allows it.
@MainActor @Observable
final class AppUpdater {
    private(set) var canCheckForUpdates = false
    private(set) var automaticallyChecks = false
    let isRunning: Bool
    @ObservationIgnored private let controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
    @ObservationIgnored private var observers: Set<AnyCancellable> = []

    init() {
        isRunning = Self.mayStart(
            arguments: ProcessInfo.processInfo.arguments, environment: ProcessInfo.processInfo.environment,
            publicKey: Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)
        guard isRunning else { return }
        controller.startUpdater()
        // Sparkle changes both on the main thread.
        controller.updater.publisher(for: \.canCheckForUpdates)
            .sink { [weak self] value in MainActor.assumeIsolated { self?.canCheckForUpdates = value } }
            .store(in: &observers)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates)
            .sink { [weak self] value in MainActor.assumeIsolated { self?.automaticallyChecks = value } }
            .store(in: &observers)
    }

    /// Tests, the demo and a redirected data folder stay offline unless SMARTSPOOL_ALLOW_UPDATES=1.
    /// A build without a real signing key never updates.
    static func mayStart(arguments: [String], environment: [String: String], publicKey: String?) -> Bool {
        guard let publicKey, !publicKey.isEmpty, publicKey != "REPLACE_ME" else { return false }
        if environment["SMARTSPOOL_ALLOW_UPDATES"] == "1" { return true }
        return environment["XCTestConfigurationFilePath"] == nil && environment["SMARTSPOOL_DATA_DIR"] == nil
            && !arguments.contains("--demo")
    }

    func checkForUpdates() {
        controller.updater.checkForUpdates()
    }

    /// Only for the user's own choice: Sparkle remembers it.
    func setAutomaticallyChecks(_ enabled: Bool) {
        guard isRunning else { return }
        controller.updater.automaticallyChecksForUpdates = enabled
    }
}

struct CheckForUpdatesButton: View {
    let updater: AppUpdater

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheckForUpdates)
    }
}
