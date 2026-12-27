import AppKit
import XCTest

/// Drives the real app against a throwaway data folder; the user's inventory is never touched.
@MainActor
final class WorkflowTests: XCTestCase {
    private var app: XCUIApplication!
    private var folder: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ssui-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let app, (testRun?.failureCount ?? 0) > 0 {
            // The app's own window and element tree only, never the rest of the desktop.
            if app.windows.firstMatch.exists { attach(XCTAttachment(screenshot: app.windows.firstMatch.screenshot()), "window") }
            attach(XCTAttachment(string: app.debugDescription), "elements")
        }
        app?.terminate()
        try? FileManager.default.removeItem(at: folder)
    }

    private func attach(_ attachment: XCTAttachment, _ name: String) {
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func launch() {
        app = XCUIApplication()
        app.launchEnvironment["SMARTSPOOL_DATA_DIR"] = folder.appendingPathComponent("data").path
        // Preferences are not isolated by the data folder: ask for the grid these tests click in.
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-libraryLayout", "gallery"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "SmartSpool did not come to the front")
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
    }

    /// Hands the running app a file or link as Finder does. `XCUIApplication.open` asks for a second
    /// instance, which the app forbids so that two copies never write one inventory.
    private func deliver(_ url: URL) throws {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "dev.lippalabs.smartspool")
        let application = try XCTUnwrap(running.first?.bundleURL, "SmartSpool is not running")
        let opened = expectation(description: "opened")
        NSWorkspace.shared.open([url], withApplicationAt: application, configuration: .init()) { _, error in
            XCTAssertNil(error)
            opened.fulfill()
        }
        wait(for: [opened], timeout: 10)
    }

    private func field(_ label: String) -> XCUIElement { app.sheets.textFields[label] }

    private func type(_ text: String, into label: String) {
        let element = field(label)
        XCTAssertTrue(element.waitForExistence(timeout: 5), "No field “\(label)”")
        element.click()
        // Typing before focus arrives loses characters.
        let focused = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [focused], timeout: 5), .completed, "No keyboard focus in “\(label)”")
        element.typeKey("a", modifierFlags: .command)
        element.typeText(text)
    }

    private func addSpool(maker: String, color: String, empty: String = "200") {
        app.typeKey("n", modifierFlags: .command)
        type(maker, into: "Manufacturer")
        type(color, into: "Color name")
        type(empty, into: "Empty spool weight (g)")
        type("25", into: "Price")
        app.sheets.buttons["Add"].click()
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))
    }

    /// Text anywhere in the window, however SwiftUI chose to expose it.
    private func shows(_ text: String, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        return app.descendants(matching: .any).matching(predicate).firstMatch.waitForExistence(timeout: timeout)
    }

    private func go(_ number: String) { app.typeKey(number, modifierFlags: .command) }

    func testAddSpoolWeighItAndKeepItAfterRelaunch() {
        launch()
        XCTAssertTrue(shows("Welcome to SmartSpool"))
        addSpool(maker: "Prusament", color: "Galaxy Black")
        go("2")
        XCTAssertTrue(shows("Galaxy Black"))
        XCTAssertTrue(shows("1 kg"))

        // Select the tile, then weigh it from the inspector.
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Galaxy Black'")).firstMatch.click()
        app.buttons["Weigh…"].firstMatch.click()
        type("843", into: "Scale reading, spool and filament (g)")
        app.sheets.buttons["Record Weight"].click()
        XCTAssertTrue(shows("643 g"))

        app.terminate()
        launch()
        go("2")
        XCTAssertTrue(shows("643 g"), "Weight was not saved")
    }

    func testRecordAPrintByHandThenUndoIt() {
        launch()
        addSpool(maker: "Polymaker", color: "Sakura Pink")
        app.typeKey("n", modifierFlags: [.command, .shift])
        type("Gift box", into: "Name")
        app.sheets.popUpButtons.firstMatch.click()
        app.menuItems.matching(NSPredicate(format: "title CONTAINS 'Sakura Pink'")).firstMatch.click()
        type("120", into: "Filament used or expected (g)")
        app.sheets.buttons["Record and Deduct"].click()
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))
        go("4")
        XCTAssertTrue(shows("Gift box"))
        XCTAssertTrue(shows("$3.00"))
        go("2")
        XCTAssertTrue(shows("880 g"))

        go("4")
        app.windows.staticTexts.matching(NSPredicate(format: "value == 'Gift box'")).firstMatch.click()
        app.toolbars.buttons["Undo"].click()
        app.buttons["Undo Deduction and Reopen"].firstMatch.click()
        go("2")
        XCTAssertTrue(shows("1 kg"))
    }

    func testRecordingAfterWeighingAsksBeforeDeducting() {
        launch()
        addSpool(maker: "Eryone", color: "Matte Green")
        go("2")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Matte Green'")).firstMatch.click()
        app.buttons["Weigh…"].firstMatch.click()
        type("1100", into: "Scale reading, spool and filament (g)")
        app.sheets.buttons["Record Weight"].click()
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))

        app.typeKey("n", modifierFlags: [.command, .shift])
        type("Vase", into: "Name")
        app.sheets.popUpButtons.firstMatch.click()
        app.menuItems.matching(NSPredicate(format: "title CONTAINS 'Matte Green'")).firstMatch.click()
        type("100", into: "Filament used or expected (g)")
        XCTAssertTrue(shows("You weighed this spool"), "It did not say why it is asking")
        XCTAssertFalse(app.sheets.buttons["Record and Deduct"].isEnabled, "It would deduct without an answer")

        // Each choice is announced with its question first, so match the end of the name.
        app.sheets.radioButtons.matching(NSPredicate(format: "label ENDSWITH 'Before I weighed it: subtract nothing'"))
            .firstMatch.click()
        app.sheets.buttons["Record and Deduct"].click()
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))
        go("2")
        XCTAssertTrue(shows("900 g"), "The weighed amount must be kept")
    }

    func testImportMultiMaterialGcodeAndCompleteIt() throws {
        launch()
        addSpool(maker: "Alpha", color: "Black")
        addSpool(maker: "Beta", color: "White")
        app.terminate()

        let gcode = folder.appendingPathComponent("keychain.gcode")
        try """
        ; generated by PrusaSlicer 2.9.8 on 2026-12-01 at 10:00:00 UTC
        G1 X1 Y1 E1
        ; filament used [mm] = 4000.00, 1000.00
        ; filament used [g] = 12.00, 3.00
        ; estimated printing time (normal mode) = 1h 2m 3s
        ; prusaslicer_config = begin
        ; filament_type = PLA;PLA
        ; prusaslicer_config = end
        """.write(to: gcode, atomically: true, encoding: .utf8)
        launch()
        try deliver(gcode)

        XCTAssertTrue(shows("keychain"))
        for (index, maker) in ["Alpha", "Beta"].enumerated() {
            app.popUpButtons["Spool for tool \(index + 1)"].click()
            app.menuItems.matching(NSPredicate(format: "title CONTAINS %@", maker)).firstMatch.click()
        }
        XCTAssertTrue(shows("enough filament"))
        app.buttons["Completed…"].click()
        app.sheets.buttons["Record and Deduct"].click()
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))
        go("2")
        XCTAssertTrue(shows("988 g"))
        XCTAssertTrue(shows("997 g"))
    }

    private func spreadsheet(_ lines: [String]) throws -> URL {
        let csv = folder.appendingPathComponent("inventory.csv")
        try lines.joined(separator: "\n").write(to: csv, atomically: true, encoding: .utf8)
        return csv
    }

    /// The import window's main button, waited for and pressed.
    private func press(_ identifier: String = "import.continue") {
        let button = app.sheets.buttons[identifier]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "No button “\(identifier)”")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: button)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 5), .completed, "“\(identifier)” stayed disabled")
        button.click()
    }

    private func column(_ index: Int) -> XCUIElement { app.sheets.popUpButtons["import.column.\(index)"] }

    private func choose(_ title: String, forColumn index: Int) {
        XCTAssertTrue(column(index).waitForExistence(timeout: 5))
        column(index).click()
        app.menuItems[title].firstMatch.click()
    }

    private let ambiguousWeights = [
        "Brand,Material,Color,Weight", "Prusament,PETG,Orange,640", "Overture,PLA,Black,820",
    ]

    /// File ▸ Import Spreadsheet…, Choose File…, then the file's path in the open panel. The app does not
    /// claim spreadsheet documents, so macOS will not hand it one the way `deliver` does.
    private func openImport(_ csv: URL) {
        app.typeKey("i", modifierFlags: [.command, .shift])
        press("import.chooseFile")
        let panel = app.dialogs.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "No open panel")
        app.typeKey("g", modifierFlags: [.command, .shift])
        XCTAssertTrue(panel.sheets.firstMatch.waitForExistence(timeout: 5), "No Go to Folder field")
        app.typeText(csv.path)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(panel.sheets.firstMatch.waitForNonExistence(timeout: 5))
        app.typeKey(.return, modifierFlags: [])
    }

    func testImportSpreadsheet() throws {
        let csv = try spreadsheet([
            "Brand,Type,Colour,Weight left (g),Cost", "Prusament,PETG,Orange,640,29.99",
            "Hatchbox,PLA,White,\"1,000\",22",
        ])
        launch()
        openImport(csv)

        press()  // Table
        press()  // Columns
        press()  // Check: the heading states the unit
        press()  // Preview
        XCTAssertTrue(app.sheets.buttons["Import 2 Spools"].waitForExistence(timeout: 5))
        press("import.import")
        press("import.done")
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(shows("640 g"))
        XCTAssertTrue(shows("Imported 2 spools"))
    }

    func testImportAsksWhatAnAmbiguousWeightIs() throws {
        let csv = try spreadsheet(ambiguousWeights)
        launch()
        openImport(csv)
        press()  // Table
        XCTAssertTrue(shows("Needs your answer"))
        XCTAssertFalse(app.sheets.buttons["import.continue"].isEnabled, "It would guess the weight")
        choose("Remaining weight", forColumn: 3)
        press()  // Columns
        XCTAssertTrue(app.sheets.buttons["import.unit.confirm"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.sheets.buttons["import.continue"].isEnabled, "It would assume the unit")
        press("import.unit.confirm")
        press()  // Check
        press()  // Preview
        press("import.import")
        press("import.done")
        XCTAssertTrue(shows("640 g"))
        XCTAssertTrue(shows("820 g"))
    }

    func testImportWithABadCellCorrectedInThePreview() throws {
        let csv = try spreadsheet([
            "Brand,Material,Color,Amount Left (g)", "Prusament,PETG,Orange,640", "Overture,PLA,Black,lots",
            "Polymaker,ASA,White,820",
        ])
        launch()
        openImport(csv)
        press()  // Table
        press()  // Columns
        press()  // Check
        type("350", into: "import.correction.3.3")
        press("import.apply.3.3")
        press()  // Preview
        XCTAssertTrue(app.sheets.buttons["Import 3 Spools"].waitForExistence(timeout: 5))
        press("import.import")
        press("import.done")
        XCTAssertTrue(shows("350 g"))
    }

    func testImportKeepsChoicesWhenGoingBack() throws {
        let csv = try spreadsheet(ambiguousWeights)
        launch()
        openImport(csv)
        press()  // Table
        choose("Remaining weight", forColumn: 3)
        press()  // Columns
        press("import.unit.confirm")
        press("import.back")
        XCTAssertEqual(column(3).value as? String, "Remaining weight")
        press("import.back")
        press()  // Table
        XCTAssertEqual(column(3).value as? String, "Remaining weight")
        press()  // Columns
        XCTAssertTrue(app.sheets.popUpButtons["import.unit"].waitForExistence(timeout: 5), "Asked about the unit again")
        press("import.cancel")
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(shows("Welcome to SmartSpool"), "Cancelling must add nothing")
    }

    func testInvalidInputIsExplainedAndNothingIsSaved() {
        launch()
        app.typeKey("n", modifierFlags: .command)
        type("abc", into: "Original net weight (g)")
        app.sheets.buttons["Add"].click()
        XCTAssertTrue(shows("Enter the original net weight"))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(shows("Welcome to SmartSpool"))
    }

    func testKeyboardReachesEveryScreen() {
        launch()
        for (number, title) in [
            ("2", "Filament Library"), ("3", "Print Jobs"), ("4", "Print History"), ("5", "Printers"),
            ("6", "Analytics"), ("7", "Settings"), ("1", "Overview"),
        ] {
            go(number)
            let window = app.windows.matching(NSPredicate(format: "title BEGINSWITH %@", title)).firstMatch
            XCTAssertTrue(window.waitForExistence(timeout: 5), "⌘\(number) did not open \(title)")
        }
    }

    func testSpoolLinkOpensThatSpool() throws {
        launch()
        addSpool(maker: "Overture", color: "Clear Blue")
        go("2")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Clear Blue'")).firstMatch.click()
        let code = app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH 'SS-'")).firstMatch
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        let text = try XCTUnwrap(code.value as? String)
        go("6")
        try deliver(try XCTUnwrap(URL(string: "smartspool://spool/\(text)")))
        XCTAssertTrue(app.windows.matching(NSPredicate(format: "title BEGINSWITH 'Filament Library'")).firstMatch
            .waitForExistence(timeout: 5))
        XCTAssertTrue(shows(text))
    }

    /// Simulated printer only. A print sent from the slicer leaves no job, so it is recorded from the report.
    func testFlashforgeReportCanBeRecordedWithoutAJob() async throws {
        let printer = try MockPrusaLink()
        try await printer.control("ff-reset")
        launch()
        addSpool(maker: "Flashforge", color: "Orange")

        go("5")
        app.buttons["Add Printer…"].click()
        app.sheets.popUpButtons.firstMatch.click()
        app.menuItems["Flashforge Adventurer 5M / 5M Pro"].click()
        type("Mock 5M", into: "Name")
        type(printer.address, into: "Address")
        type("SNMOCK0001", into: "Serial number")
        let code = app.sheets.secureTextFields.firstMatch
        code.click()
        code.typeText("12345678")
        app.sheets.buttons["Test Connection"].click()
        XCTAssertTrue(shows("Connected. Firmware 3.1.5.", timeout: 10))
        app.sheets.buttons["Save"].click()
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 10))

        XCTAssertTrue(shows("started bracket.gcode", timeout: 20))
        try await printer.control("ff-finish")
        app.toolbars.buttons["Check Now"].click()
        XCTAssertTrue(shows("reports bracket.gcode finished", timeout: 20))

        app.buttons["Record It…"].click()
        XCTAssertEqual(app.sheets.textFields["Name"].value as? String, "bracket")
        XCTAssertEqual(app.sheets.textFields["Filament used or expected (g)"].value as? String, "12.4")
        app.sheets.popUpButtons.firstMatch.click()
        app.menuItems.matching(NSPredicate(format: "title CONTAINS 'Orange'")).firstMatch.click()
        app.sheets.buttons["Record and Deduct"].click()
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Record It…"].waitForNonExistence(timeout: 5), "The report must be settled")

        go("2")
        XCTAssertTrue(shows("988 g left"))  // 1000 − 12.4, shown in whole grams
    }

    /// Simulated printer only; no real hardware is involved.
    func testPrinterReportsAreSuggestionsUntilConfirmed() async throws {
        let printer = try MockPrusaLink()
        try await printer.control("reset")
        launch()
        addSpool(maker: "Prusament", color: "Orange")

        app.typeKey("n", modifierFlags: [.command, .shift])
        type("benchy", into: "Name")
        app.sheets.popUpButtons.firstMatch.click()
        app.menuItems.matching(NSPredicate(format: "title CONTAINS 'Orange'")).firstMatch.click()
        type("15", into: "Filament used or expected (g)")
        app.sheets.switches.firstMatch.click()
        app.sheets.buttons["Add as Planned"].click()
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))

        go("5")
        app.buttons["Add Printer…"].click()
        type("Mock MK4", into: "Name")
        type(printer.address, into: "Address")
        app.sheets.popUpButtons.element(boundBy: 1).click()  // Sign in with
        app.menuItems["API key"].click()
        let key = app.sheets.secureTextFields.firstMatch
        key.click()
        key.typeText("test-key")
        app.sheets.buttons["Test Connection"].click()
        if !shows("Connected.", timeout: 10) {
            XCTFail("Connection test failed. Sheet: " + app.sheets.firstMatch.staticTexts.allElementsBoundByIndex
                .compactMap { $0.value as? String }.joined(separator: " | "))
        }
        app.sheets.buttons["Save"].click()
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 10))

        XCTAssertTrue(shows("started benchy.gcode", timeout: 20))
        app.buttons["Mark as Printing"].click()

        try await printer.control("finish")
        app.toolbars.buttons["Check Now"].click()
        XCTAssertTrue(shows("reports benchy.gcode finished", timeout: 20))
        go("2")
        XCTAssertTrue(shows("1 kg"), "A printer report alone must not deduct filament")

        go("5")
        app.buttons["Confirm Completed…"].click()
        app.sheets.buttons["Record and Deduct"].click()
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))
        go("2")
        XCTAssertTrue(shows("985 g"))
        let methods = try await printer.control("methods")
        XCTAssertEqual(methods, ["GET"], "SmartSpool must never send commands")

        // Also removes the test password from the Keychain.
        go("5")
        app.staticTexts.matching(NSPredicate(format: "value == 'Mock MK4'")).firstMatch.rightClick()
        app.menuItems["Remove…"].click()
        app.buttons["Remove Mock MK4"].firstMatch.click()
        XCTAssertTrue(shows("No printers"))
    }

    func testErrorsAppearOverTheOpenSheet() {
        launch()
        addSpool(maker: "Hatchbox", color: "White")
        app.typeKey("n", modifierFlags: [.command, .shift])
        type("Too big", into: "Name")
        app.sheets.popUpButtons.firstMatch.click()
        app.menuItems.matching(NSPredicate(format: "title CONTAINS 'White'")).firstMatch.click()
        type("5000", into: "Filament used or expected (g)")
        app.sheets.buttons["Record and Deduct"].click()
        XCTAssertTrue(shows("is needed", timeout: 5), "The error was not shown while the sheet was open")
        app.buttons["OK"].firstMatch.click()
        XCTAssertTrue(app.sheets.buttons["Record and Deduct"].exists)
    }
}
