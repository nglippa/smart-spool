import AppKit
import XCTest

/// Takes a prepared test copy of SmartSpool through an update, using Sparkle's own windows.
///
/// Set `TEST_RUNNER_SMARTSPOOL_UPDATE_APP` to the copy; without it these tests are skipped. The copy must
/// not be able to reach the real app's data or preferences:
/// - its own bundle identifier, not `dev.lippalabs.smartspool`;
/// - `SUFeedURL` served from this Mac, offering a newer build;
/// - `LSEnvironment` with `SMARTSPOOL_DATA_DIR` and `SMARTSPOOL_ALLOW_UPDATES=1`, in this build **and in
///   the newer one**: after installing, Sparkle relaunches the app, not the test.
///
/// Run them with `scripts/test-update-ui.sh`, one at a time and in name order: the runner is sandboxed, so the
/// script sets the copy's preferences between tests. The last one replaces the copy.
@MainActor
final class UpdateTests: XCTestCase {
    private var app: XCUIApplication!
    private var url: URL!
    private var identifier = ""
    private var environment: [String: String] = [:]

    private struct Unprepared: Error, CustomStringConvertible {
        let description: String
    }

    override func setUp() async throws {
        continueAfterFailure = false
        let path = ProcessInfo.processInfo.environment["SMARTSPOOL_UPDATE_APP"] ?? ""
        try XCTSkipIf(path.isEmpty, "SMARTSPOOL_UPDATE_APP is not set")
        url = URL(fileURLWithPath: path)

        let info = try info()
        identifier = info["CFBundleIdentifier"] as? String ?? ""
        environment = info["LSEnvironment"] as? [String: String] ?? [:]
        let feed = URL(string: info["SUFeedURL"] as? String ?? "")?.host()
        let data = environment["SMARTSPOOL_DATA_DIR"] ?? ""
        guard !identifier.isEmpty, identifier != "dev.lippalabs.smartspool" else {
            throw Unprepared(description: "The copy needs a bundle identifier of its own.")
        }
        guard feed == "127.0.0.1" || feed == "localhost" else {
            throw Unprepared(description: "The copy must read its update feed from this Mac.")
        }
        guard !data.isEmpty, !data.hasSuffix("Library/Application Support/SmartSpool"),
            environment["SMARTSPOOL_ALLOW_UPDATES"] == "1"
        else {
            throw Unprepared(
                description: "The copy needs LSEnvironment with its own SMARTSPOOL_DATA_DIR and SMARTSPOOL_ALLOW_UPDATES=1.")
        }
    }

    override func tearDown() async throws {
        guard !identifier.isEmpty, identifier != "dev.lippalabs.smartspool" else { return }
        if let app {
            if (testRun?.failureCount ?? 0) > 0 {
                let elements = XCTAttachment(string: app.debugDescription)
                elements.name = "elements"
                elements.lifetime = .keepAlways
                add(elements)
            }
            app.terminate()
        }
    }

    // MARK: - Cases

    func test1TheScheduledCheckOffersTheUpdateAtLaunch() {
        launch()
        XCTAssertTrue(offered(), "No update was offered")
        XCTAssertTrue(app.buttons["Remind Me Later"].exists)
        app.buttons["Remind Me Later"].click()
    }

    func test2TheMenuItemOpensSparklesWindow() {
        launch()
        XCTAssertFalse(app.buttons["Install Update"].waitForExistence(timeout: 5))
        checkFromTheMenu()
        XCTAssertTrue(app.buttons["Install Update"].waitForExistence(timeout: 30))
    }

    func test3TheSettingsSwitchTurnsAutomaticChecksOff() {
        launch()
        openSettings()
        let toggle = app.descendants(matching: .any)["settings.automaticUpdates"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "No automatic-check switch")
        XCTAssertEqual(value(of: toggle), "1", "Automatic checks should start on")
        // The last section, below the bottom of a small window.
        for _ in 0..<10 where !toggle.isHittable {
            app.windows["main"].scrollViews.element(boundBy: 1).scroll(byDeltaX: 0, deltaY: -200)
        }
        toggle.click()
        XCTAssertEqual(value(of: toggle), "0")
    }

    /// After test3, with a check due again, so only the switch can stop it.
    func test4WithAutomaticChecksOffOnlyTheMenuChecks() {
        launch()
        XCTAssertFalse(offered(), "Checked although automatic checks are off")
        checkFromTheMenu()
        XCTAssertTrue(app.buttons["Install Update"].waitForExistence(timeout: 30))
    }

    func test5InstallingTheUpdateShowsTheNewVersion() throws {
        let old = try version()
        launch()
        XCTAssertTrue(offered(), "No update was offered")
        app.buttons["Install Update"].click()
        // Downloaded and unpacked; Sparkle asks before it relaunches.
        let relaunch = app.buttons["SUStatusInstallAndRelaunch"]
        XCTAssertTrue(relaunch.waitForExistence(timeout: 180), "No Install and Relaunch button")
        let before = Set(running().map(\.processIdentifier))
        relaunch.click()

        XCTAssertTrue(
            wait(120) { (try? self.version()).map { $0 != old } == true }, "The app on disk was not replaced")
        XCTAssertTrue(
            wait(60) { self.running().contains { !before.contains($0.processIdentifier) && $0.isFinishedLaunching } },
            "The new version did not relaunch")
        XCTAssertEqual(
            try info()["LSEnvironment"] as? [String: String], environment,
            "The newer build must carry the same LSEnvironment as the old one")

        // Attaches to the relaunched copy rather than starting another.
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        openSettings()
        let new = try version()
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", new, new)
        XCTAssertTrue(
            app.descendants(matching: .any).matching(predicate).firstMatch.waitForExistence(timeout: 10),
            "Settings does not show \(new)")
    }

    // MARK: - Steps

    /// Read from disk each time: the install replaces it.
    private func info() throws -> [String: Any] {
        let plist = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any])
    }

    /// As Settings ▸ About writes it.
    private func version() throws -> String {
        let info = try info()
        let short = try XCTUnwrap(info["CFBundleShortVersionString"] as? String)
        let build = try XCTUnwrap(info["CFBundleVersion"] as? String)
        return "\(short) (\(build))"
    }

    private func launch() {
        app = XCUIApplication(url: url)
        // Whether a test launch applies LSEnvironment is not promised, so it is passed as well.
        app.launchEnvironment = environment
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "--window=1180x900"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "The test copy did not come to the front")
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
    }

    /// Whether a scheduled check put up its alert. Sparkle holds a late one until the app is next activated.
    private func offered() -> Bool {
        let install = app.buttons["Install Update"]
        if install.waitForExistence(timeout: 15) { return true }
        XCUIApplication(bundleIdentifier: "com.apple.finder").activate()
        app.activate()
        return install.waitForExistence(timeout: 5)
    }

    private func checkFromTheMenu() {
        // The second menu is the app's own, whatever the copy is called.
        app.menuBars.menuBarItems.element(boundBy: 1).click()
        let item = app.menuItems["Check for Updates…"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "No “Check for Updates…” menu item")
        XCTAssertTrue(wait(10) { item.isEnabled }, "“Check for Updates…” stayed disabled")
        item.click()
    }

    private func openSettings() { app.typeKey(",", modifierFlags: .command) }

    private func value(of element: XCUIElement) -> String { element.value.map { "\($0)" } ?? "" }

    private func running() -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
    }

    private func wait(_ timeout: TimeInterval, until condition: () -> Bool) -> Bool {
        let end = Date(timeIntervalSinceNow: timeout)
        while !condition() {
            if Date() > end { return false }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
        }
        return true
    }
}
