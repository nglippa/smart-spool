import Foundation
import Testing
@testable import SmartSpoolKit

/// One test per finding of the release review. Numbers refer to docs/reviews.
@Suite struct CountRuleRegressions {
    private let gross = { (net: Double) in Grams(net + 200) }  // pla() has a 200 g empty spool

    private func printed(_ store: InventoryStore) async throws -> (Spool, PrintExecution, [Consumption]) {
        let spool = try await store.addSpool(NewSpool(pla()))
        let execution = try #require(try await store.addJob(job([100])).execution)
        let use = [Consumption(tool: 0, spoolID: spool.id, grams: Grams(100), basis: .estimated)]
        try await store.finish(execution.id, as: .completed, consumption: use)
        return (spool, execution, use)
    }

    private func lastEntry(_ store: InventoryStore, _ kind: LedgerKind) async throws -> UUID {
        try #require(try await store.snapshot().ledger.last { $0.kind == kind }).id
    }

    @Test func n1_aMisreadCannotBeUndoneOnceAReopenDependsOnIt() async throws {
        let store = try makeStore()
        let (spool, execution, _) = try await printed(store)
        try await store.weigh(spoolID: spool.id, gross: gross(850))  // misread
        let weighing = try await lastEntry(store, .weighing)
        try await store.reopen(execution.id)
        await #expect(throws: InventoryError.self) { try await store.reverse(entryID: weighing) }
        #expect(try await store.balance(spool.id) == Grams(850))

        // The way out is to count again; the print is then recorded without deducting twice.
        try await store.weigh(spoolID: spool.id, gross: gross(900))
        try await store.finish(
            execution.id, as: .completed,
            consumption: [
                Consumption(tool: 0, spoolID: spool.id, grams: Grams(100), basis: .estimated, coveredByWeighing: true)
            ])
        #expect(try await store.balance(spool.id) == Grams(900))
    }

    @Test func n2_aCountUnderACoveredPrintCannotBeUndone() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        let execution = try #require(try await store.addJob(job([100])).execution)
        try await store.weigh(spoolID: spool.id, gross: gross(900))
        let weighing = try await lastEntry(store, .weighing)
        try await store.finish(
            execution.id, as: .completed,
            consumption: [
                Consumption(tool: 0, spoolID: spool.id, grams: Grams(100), basis: .estimated, coveredByWeighing: true)
            ])
        await #expect(throws: InventoryError.self) { try await store.reverse(entryID: weighing) }
        // Once the print is reopened nothing depends on the count, so it can be taken back.
        try await store.reopen(execution.id)
        try await store.reverse(entryID: weighing)
        #expect(try await store.balance(spool.id) == Grams(1000))
    }

    @Test func n3_setRemainingIsACountAndTheQuestionIsAsked() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        let execution = try #require(try await store.addJob(job([100])).execution)
        try await store.setRemaining(spoolID: spool.id, to: Grams(900))
        var use = [Consumption(tool: 0, spoolID: spool.id, grams: Grams(100), basis: .estimated)]
        await #expect(throws: InventoryError.self) {
            try await store.finish(execution.id, as: .completed, consumption: use)
        }
        #expect(try await store.balance(spool.id) == Grams(900))
        use[0].coveredByWeighing = true
        try await store.finish(execution.id, as: .completed, consumption: use)
        #expect(try await store.balance(spool.id) == Grams(900))
    }

    @Test func n4_aPrintEnteredByHandAfterWeighingMustBeAnswered() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        try await store.weigh(spoolID: spool.id, gross: gross(900))
        await #expect(throws: InventoryError.self) {
            try await store.recordPrint(job([100]), spoolID: spool.id, grams: Grams(100), completed: true)
        }
        #expect(try await store.snapshot().jobs.isEmpty)
        try await store.recordPrint(
            job([100]), spoolID: spool.id, grams: Grams(100), completed: true, coveredByWeighing: false)
        #expect(try await store.balance(spool.id) == Grams(800))
    }

    @Test func aSpoolThatWasNeverCountedCannotSkipADeduction() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        await #expect(throws: InventoryError.self) {
            try await store.recordPrint(
                job([100]), spoolID: spool.id, grams: Grams(100), completed: true, coveredByWeighing: true)
        }
    }

    @Test func n7_oneRequestFromADoubleClickIsRecordedOnce() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        let request = UUID()
        for _ in 0..<2 {
            try await store.adjust(spoolID: spool.id, kind: .waste, delta: Grams(-50), requestID: request)
        }
        #expect(try await store.balance(spool.id) == Grams(950))
    }

    @Test func n12_aRemovedSpoolDoesNotBlockUndoingAPrint() async throws {
        let store = try makeStore()
        let first = try await store.addSpool(NewSpool(pla("A")))
        let second = try await store.addSpool(NewSpool(pla("B")))
        let execution = try #require(try await store.addJob(job([100, 100])).execution)
        try await store.finish(
            execution.id, as: .completed,
            consumption: [
                Consumption(tool: 0, spoolID: first.id, grams: Grams(100), basis: .estimated),
                Consumption(tool: 1, spoolID: second.id, grams: Grams(100), basis: .estimated),
            ])
        try await store.voidSpool(first.id)
        try await store.reopen(execution.id)
        #expect(try await store.balance(first.id) == .zero)
        #expect(try await store.balance(second.id) == Grams(1000))
    }

    private func use(_ spool: Spool, covered: Bool? = nil) -> [Consumption] {
        [Consumption(tool: 0, spoolID: spool.id, grams: Grams(100), basis: .estimated, coveredByWeighing: covered)]
    }

    /// Weighed once after two prints: recording the first must not stop the question for the second.
    @Test func theQuestionSurvivesAnotherCoveredPrintAndByHandEntries() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        let first = try #require(try await store.addJob(job([100])).execution)
        var other = job([100])
        other.fileHash = "second"
        let second = try #require(try await store.addJob(other).execution)
        try await store.weigh(spoolID: spool.id, gross: gross(800))
        try await store.finish(first.id, as: .completed, consumption: use(spool, covered: true))
        try await store.adjust(spoolID: spool.id, kind: .waste, delta: Grams(-10))
        await #expect(throws: InventoryError.self) {
            try await store.finish(second.id, as: .completed, consumption: use(spool))
        }
        var third = job([100])
        third.fileHash = "third"
        let later = try #require(try await store.addJob(third).execution)
        await #expect(throws: InventoryError.self) {
            try await store.finish(later.id, as: .completed, consumption: use(spool))
        }
        #expect(try await store.balance(spool.id) == Grams(790))
    }

    @Test func recordingAgainOnARemovedSpoolKeepsTheUse() async throws {
        let store = try makeStore()
        let (spool, execution, consumption) = try await printed(store)
        try await store.voidSpool(spool.id)
        try await store.reopen(execution.id)
        try await store.finish(execution.id, as: .failed, consumption: consumption)
        #expect(try await store.balance(spool.id) == .zero)
        #expect(try await store.snapshot().used(byExecution: execution.id) == Grams(100))
    }

    @Test func printEntriesAreUndoneOnlyByReopening() async throws {
        let store = try makeStore()
        _ = try await printed(store)
        let entry = try await lastEntry(store, .printCompleted)
        await #expect(throws: InventoryError.self) { try await store.reverse(entryID: entry) }
    }
}

@Suite struct PrinterReportRegressions {
    private let printer = UUID()

    private func library(_ names: [String]) async throws -> (InventoryStore, [PrintExecution], Spool) {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        var executions: [PrintExecution] = []
        for name in names {
            var item = job([10])
            item.name = name
            item.fileHash = UUID().uuidString
            executions.append(try #require(try await store.addJob(item).execution))
        }
        return (store, executions, spool)
    }

    private func report(_ file: String, id: Int = 1, printer: UUID? = nil, after seconds: TimeInterval = 60)
        -> PrinterSuggestion
    {
        PrinterSuggestion(
            printerID: printer ?? self.printer, jobID: id, fileName: file, kind: .finished,
            date: Date().addingTimeInterval(seconds))
    }

    @Test func n5_aLateReportWarnsThatThePrintWasAlreadyRecorded() async throws {
        let (store, executions, spool) = try await library(["benchy", "benchy"])
        try await store.finish(
            executions[0].id, as: .completed,
            consumption: [Consumption(tool: 0, spoolID: spool.id, grams: Grams(10), basis: .estimated)])
        let snapshot = try await store.snapshot()
        let late = report("benchy.gcode")
        #expect(PrintMatching.openPrint(for: late, in: snapshot)?.id == executions[1].id)
        #expect(PrintMatching.alreadyRecorded(for: late, in: snapshot)?.id == executions[0].id)
    }

    @Test func n6_recordingOnePrintKeepsOtherPrintersReports() async throws {
        let (store, executions, _) = try await library(["benchy"])
        let reports = [report("benchy.gcode"), report("benchy.gcode", printer: UUID()), report("benchy.gcode", id: 2)]
        let left = PrintMatching.reports(
            reports, after: executions[0], job: try await store.snapshot().job(executions[0].jobID))
        #expect(left.count == 2)
    }

    @Test func aLinkedReportIsTheOnlyOneRemoved() async throws {
        let (store, executions, _) = try await library(["benchy"])
        try await store.setState(.printing, of: executions[0].id, printerID: printer, printerJobID: 2)
        let snapshot = try await store.snapshot()
        // Another printer numbers its own jobs, so its job 2 is a different print.
        let reports = [
            report("benchy.gcode", id: 2, printer: UUID()), report("benchy.gcode", id: 1),
            report("benchy.gcode", id: 2),
        ]
        let left = PrintMatching.reports(reports, after: snapshot.executions[0], job: snapshot.jobs.first)
        #expect(left == Array(reports.prefix(2)))
    }

    @Test func aReportAboutARecordedJobOffersNothingElse() async throws {
        let (store, executions, spool) = try await library(["benchy", "benchy"])
        try await store.setState(.printing, of: executions[0].id, printerID: printer, printerJobID: 7)
        try await store.finish(
            executions[0].id, as: .completed,
            consumption: [Consumption(tool: 0, spoolID: spool.id, grams: Grams(10), basis: .estimated)])
        #expect(PrintMatching.openPrint(for: report("benchy.gcode", id: 7), in: try await store.snapshot()) == nil)
    }

    @Test func twoPossiblePrintsStayUnmatched() async throws {
        let (store, _, _) = try await library(["benchy", "benchy"])
        #expect(PrintMatching.openPrint(for: report("benchy.gcode"), in: try await store.snapshot()) == nil)
    }

    @Test func aPrintQueuedAfterTheReportIsNeverMatched() async throws {
        let (store, _, _) = try await library(["benchy"])
        let old = report("benchy.gcode", after: -3600)
        #expect(PrintMatching.openPrint(for: old, in: try await store.snapshot()) == nil)
    }

    /// The same finished report, again and again, including after the app restarts.
    @Test func repeatedFinishedReportsRaiseOneEvent() throws {
        var observer = PrintObserver()
        let printing = PrinterStatus(state: .printing, jobID: 9, fileName: "a.gcode")
        let finished = PrinterStatus(state: .finished, jobID: 9, fileName: "a.gcode")
        var events: [PrinterEvent] = []
        for status in [printing, finished, finished, finished] {
            if let event = observer.observe(status) { events.append(event) }
        }
        observer = try JSONDecoder().decode(PrintObserver.self, from: JSONEncoder().encode(observer))
        for status in [finished, finished] {
            if let event = observer.observe(status) { events.append(event) }
        }
        #expect(events.filter { if case .finished = $0 { true } else { false } }.count == 1)
    }
}

@Suite struct ImportAndRecoveryRegressions {
    private func preview(_ header: [String], _ row: [String]) -> ImportRow? {
        let sheet = Sheet(name: "s", rows: [header, row])
        var mapping = SpreadsheetImporter.guess(sheet, currency: "USD")
        mapping.defaultMaterial = "PLA"
        return SpreadsheetImporter.preview(sheet, mapping: mapping, existing: []).first
    }

    @Test(arguments: ["Remaining (%)", "Remaining %", "% Remaining"])
    func n8_percentColumnsAreNotGrams(header: String) {
        #expect(preview(["Brand", header], ["X", "75"])?.spools.first?.remaining == Grams(750))
    }

    @Test func n8_usedPercent() {
        #expect(preview(["Brand", "Used %"], ["X", "75"])?.spools.first?.remaining == Grams(250))
    }

    @Test func n8_lengthIsNeverReadAsWeight() {
        let mapping = SpreadsheetImporter.guess(
            Sheet(name: "s", rows: [["Brand", "Remaining (m)"], ["X", "75"]]), currency: "USD")
        #expect(mapping.columns[.remainingWeight] == nil)
    }

    /// Exporting then importing any weight, to the milligram, gives the same weight.
    @Test func n9_exportedWeightsReadBackExactly() async throws {
        var random = SplitMix64(state: 3)
        var weights: [Int64] = [2345, 1_250, 12_000, 999, 1, 1_000_000]
        weights += (0..<300).map { _ in Int64.random(in: 1...5_000_000, using: &random) }
        let store = try makeStore()
        for weight in weights {
            var spool = pla("\(weight)")
            spool.originalNetWeight = Grams(5000)
            try await store.addSpool(NewSpool(spool, remaining: Grams(milligrams: weight)))
        }
        let url = try writeFile(CSVExporter.inventory(try await store.snapshot()), "export.csv")
        let sheet = try #require(try SpreadsheetReader.read(url: url).first)
        let rows = SpreadsheetImporter.preview(
            sheet, mapping: SpreadsheetImporter.guess(sheet, currency: "USD"), existing: [])
        let read = rows.flatMap(\.spools).map(\.remaining.milligrams).sorted()
        #expect(read == weights.sorted())
    }

    @Test func n10_kilogramsWithoutAnOriginalWeightColumn() {
        #expect(preview(["Brand", "Remaining"], ["X", "0.75"])?.spools.first?.remaining == Grams(750))
    }

    @Test func n11_aDamagedDatabaseCanBeReplacedFromABackupWithoutBeingDeleted() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("SmartSpool.sqlite")
        let backup = directory.appendingPathComponent("good.smartspool")
        do {
            let store = try InventoryStore(url: url)
            try await store.addSpool(NewSpool(pla()))
            try await store.backup(to: backup)
        }
        for name in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + name) }
        try Data("garbage, not a database".utf8).write(to: url)
        #expect(throws: (any Error).self) { try InventoryStore(url: url) }

        // A bad backup changes nothing.
        let junk = try writeFile("junk", "junk.smartspool", in: directory)
        await #expect(throws: (any Error).self) { try await InventoryStore.recover(databaseAt: url, from: junk) }
        #expect(try Data(contentsOf: url) == Data("garbage, not a database".utf8))

        try await InventoryStore.recover(databaseAt: url, from: backup)
        #expect(try await InventoryStore(url: url).snapshot().spools.count == 1)
        let kept = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(kept.contains { $0.contains(".damaged-") })
    }

    @Test func recoveryNeverReplacesANewerVersionsData() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("SmartSpool.sqlite")
        let backup = directory.appendingPathComponent("old.smartspool")
        do {
            let store = try InventoryStore(url: url)
            try await store.backup(to: backup)
        }
        try SQLiteDatabase(path: url.path).execute("PRAGMA user_version = 99")
        await #expect(throws: InventoryError.self) { try await InventoryStore.recover(databaseAt: url, from: backup) }
        #expect(try SQLiteDatabase(path: url.path).scalar("PRAGMA user_version").int == 99)
    }

    @Test func spreadsheetNumberCellsAreNeverReadAsThousands() {
        #expect(XLSXReader.number("2.345", kind: .plain, epoch1904: false) == "2.3450")
    }

    @Test func aBareFractionInAPercentColumnIsQueried() {
        #expect(preview(["Brand", "Remaining %"], ["X", "0.75"])?.warnings.contains { $0.contains("fraction") } == true)
    }

    @Test func n14_manyCopiesCanCreateTheDatabaseAtOnce() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for round in 0..<10 {
            let url = directory.appendingPathComponent("\(round).sqlite")
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<8 { group.addTask { _ = try InventoryStore(url: url) } }
                try await group.waitForAll()
            }
        }
    }

    @Test func n15_anAbsurdDurationInTheInboxIsRejected() throws {
        let inbox = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: inbox) }
        let slice = ImportedSlice(
            fileName: "x.gcode", fileHash: "ab", metadata: SliceMetadata(estimatedSeconds: Int.max, tools: []))
        try SlicerInbox.deposit(slice, into: inbox)
        #expect(SlicerInbox.pending(in: inbox).isEmpty)
    }

    @Test func safetyCopiesFromRestoresInTheSameSecondAreBothKept() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try InventoryStore(url: directory.appendingPathComponent("a.sqlite"))
        let backup = directory.appendingPathComponent("b.smartspool")
        try await store.backup(to: backup)
        let safety = directory.appendingPathComponent("safety")
        try FileManager.default.createDirectory(at: safety, withIntermediateDirectories: true)
        for _ in 0..<3 { try await store.restore(from: backup, safetyDirectory: safety) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: safety.path).count == 3)
    }
}

/// Files written by real, notarized PrusaSlicer builds slicing a generated 20 mm cube.
@Suite struct RealSlicerFixtureTests {
    private func read(_ name: String) throws -> SliceMetadata {
        try SliceReader.read(url: fixture(name), displayName: nil).metadata
    }

    @Test(arguments: ["2.9.8-plain.gcode", "2.9.8-binary.bgcode"])
    func oneMaterial(name: String) throws {
        let metadata = try read("prusaslicer-" + name)
        #expect(metadata.slicerVersion == "2.9.8")
        #expect(metadata.estimatedSeconds == 834)
        #expect(metadata.tools.map(\.grams) == [Grams(milligrams: 4460)])
        #expect(metadata.tools.first?.material == "PLA")
        #expect(metadata.warnings.isEmpty)
    }

    @Test(arguments: ["2.9.8", "2.9.7"])
    func twoMaterials(version: String) throws {
        let metadata = try read("prusaslicer-\(version)-multi.gcode")
        #expect(metadata.tools.map(\.grams) == [Grams(milligrams: 2190), Grams(milligrams: 2320)])
        #expect(metadata.tools.map(\.material) == ["PLA", "PETG"])
    }

    @Test func noDensityMeansUnknownNotZero() throws {
        let metadata = try read("prusaslicer-2.9.8-nodensity.gcode")
        #expect(metadata.tools.map(\.grams) == [nil])
        #expect(!metadata.warnings.isEmpty)
    }

    /// A half-copied file may be refused or be missing amounts, but never report different ones.
    @Test(arguments: ["2.9.8-plain.gcode", "2.9.8-binary.bgcode"])
    func truncationNeverInventsAnAmount(name: String) throws {
        let whole = try Data(contentsOf: fixture("prusaslicer-" + name))
        var random = SplitMix64(state: 5)
        let cuts = (0..<300).map { _ in Int.random(in: 0..<whole.count, using: &random) }
            + Array(max(0, whole.count - 3000)..<whole.count)
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        for cut in cuts {
            try whole.prefix(cut).write(to: url)
            guard let slice = try? SliceReader.read(url: url, displayName: nil) else { continue }
            for grams in slice.metadata.tools.compactMap(\.grams) {
                #expect(grams == Grams(milligrams: 4460), "cut at byte \(cut)")
            }
        }
    }
}

@Suite struct AmbiguousHeaderTests {
    private func columns(_ header: [String], _ row: [String]) -> [SpreadsheetField: Int] {
        SpreadsheetImporter.guess(Sheet(name: "s", rows: [header, row]), currency: "USD").columns
    }

    @Test func spoolWeightIsReadOnlyWhenItsMeaningIsClear() {
        // Alone, even a roll-sized number could be what is left, so it is asked about.
        #expect(columns(["Brand", "Spool Weight"], ["X", "750"])[.originalWeight] == nil)
        let both = columns(["Brand", "Net Weight", "Spool Weight"], ["X", "1000", "200"])
        #expect(both[.originalWeight] == 1 && both[.emptyWeight] == 2)
        let unclear = columns(["Brand", "Spool Weight"], ["X", "200"])
        #expect(unclear[.originalWeight] == nil && unclear[.emptyWeight] == nil)
        // A scale reading with the reel is neither the reel nor the roll.
        #expect(columns(["Brand", "Net Weight", "Spool Weight"], ["X", "1000", "1150"])[.emptyWeight] == nil)
        #expect(columns(["Brand", "Spool Weight"], ["X", "1150"])[.originalWeight] == nil)
    }
}

/// Workbooks written by two independent libraries (openpyxl and XlsxWriter).
@Suite struct ThirdPartyWorkbookTests {
    @Test(arguments: ["openpyxl.xlsx", "xlsxwriter.xlsx"])
    func titleRowPercentMoneyDatesAndBlankRows(name: String) throws {
        let sheet = try #require(try SpreadsheetReader.read(url: fixture(name)).first)
        let mapping = SpreadsheetImporter.guess(sheet, currency: "USD")
        let rows = SpreadsheetImporter.preview(sheet, mapping: mapping, existing: [])
        #expect(rows.flatMap(\.errors) == [])
        let spools = rows.flatMap(\.spools)
        #expect(spools.map(\.spool.manufacturer) == ["Prusament", "Hatchbox", "Overture"])
        #expect(spools.map(\.remaining) == [Grams(750), Grams(1000), Grams(375)])
        #expect(spools.map(\.spool.originalNetWeight) == [Grams(1000), Grams(1000), Grams(750)])
        #expect(spools.map { $0.spool.purchaseDate.map(ValueParsing.isoDay) } == ["2026-03-04", "2026-11-30", nil])
        #expect(spools.first?.spool.notes == "café, \"quoted\"")
    }
}

/// The question "was this print already counted?", and the facts it rests on.
@Suite struct CountQuestionTests {
    /// Set the remaining weight after a print, record a newer print, then the older one by hand.
    @Test func anOlderPrintRecordedAfterANewerOneIsStillQueried() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        try await store.setRemaining(spoolID: spool.id, to: Grams(962))
        try await store.recordPrint(
            job([50]), spoolID: spool.id, grams: Grams(50), completed: true, coveredByWeighing: false)
        var older = job([38])
        older.fileHash = "older"
        await #expect(throws: InventoryError.self) {
            try await store.recordPrint(older, spoolID: spool.id, grams: Grams(38), completed: true)
        }
        #expect(try await store.balance(spool.id) == Grams(912))
    }

    @Test func aFileSlicedAfterTheWeighingIsNotQueried() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        try await store.weigh(spoolID: spool.id, gross: Grams(1100))
        var item = job([100])
        item.metadata.slicedAt = Date()
        let execution = try #require(try await store.addJob(item).execution)
        #expect(try await store.snapshot().spoolsNeedingCountAnswer(executionID: execution.id).isEmpty)
    }

    /// The only way to enter a past failed print by hand, so it may well have run before the weighing.
    @Test func aPrintPlannedByHandIsQueriedHoweverItEnds() async throws {
        for outcome in [ExecutionState.completed, .failed, .canceled] {
            let store = try makeStore()
            let spool = try await store.addSpool(NewSpool(pla()))
            try await store.weigh(spoolID: spool.id, gross: Grams(1100))
            try await store.recordPrint(job([100]), spoolID: spool.id, grams: Grams(100), completed: false)
            let planned = try #require(try await store.snapshot().executions.first)
            #expect(try await store.snapshot().spoolsNeedingCountAnswer(executionID: planned.id) == [spool.id])
            await #expect(throws: (any Error).self) {
                try await store.finish(
                    planned.id, as: outcome,
                    consumption: [Consumption(tool: 0, spoolID: spool.id, grams: Grams(100), basis: .declared)])
            }
            #expect(try await store.balance(spool.id) == Grams(900))
        }
    }

    @Test func correctingTheRollSizeKeepsWhatWasEnteredAsLeft() async throws {
        let store = try makeStore()
        var spool = try await store.addSpool(NewSpool(pla(), remaining: Grams(750)))
        spool.originalNetWeight = Grams(750)
        try await store.updateSpool(spool)
        #expect(try await store.snapshot().spoolsNeedingCountAnswer(executionID: nil) == [spool.id])
    }

    @Test func aSpoolAddedPartUsedCountsAsAStatementOfItsWeight() async throws {
        let store = try makeStore()
        let part = try await store.addSpool(NewSpool(pla("A"), remaining: Grams(640)))
        let full = try await store.addSpool(NewSpool(pla("B")))
        let snapshot = try await store.snapshot()
        #expect(snapshot.spoolsNeedingCountAnswer(executionID: nil) == [part.id])
        #expect(snapshot.latestCount(part.id)?.remaining == Grams(640))
        #expect(snapshot.latestCount(full.id) == nil)
    }

    @Test func theCountShownIsWhatWasLeftAtThatMoment() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        try await store.weigh(spoolID: spool.id, gross: Grams(1043))
        try await store.adjust(spoolID: spool.id, kind: .waste, delta: Grams(-13))
        let count = try #require(try await store.snapshot().latestCount(spool.id))
        #expect(count.entry.kind == .weighing)
        #expect(count.remaining == Grams(843))
    }

    @Test func anAnswerDoesNotFollowTheUserToAnotherSpool() {
        var answer = CountAnswer()
        let first = UUID()
        answer[first] = true
        #expect(answer[first] == true)
        #expect(answer[UUID()] == nil)
        #expect(answer[nil] == nil)
    }

    @Test(arguments: [
        "prusaslicer-2.9.8-plain.gcode", "prusaslicer-2.9.8-binary.bgcode", "prusaslicer-2.9.7-multi.gcode",
    ])
    func realFilesSayWhenTheyWereSliced(name: String) throws {
        let slicedAt = try SliceReader.read(url: fixture(name), displayName: nil).metadata.slicedAt
        #expect(slicedAt.map(ValueParsing.isoDay)?.hasPrefix("2026-12-") == true)
    }

    @Test func aSliceTimeWithoutAZoneOrInTheFutureProvesNothing() {
        #expect(TextGCode.producedDate("2026-12-01 at 10:00:00 UTC") != nil)
        #expect(TextGCode.producedDate("2026-12-01 at 10:00:00") == nil)
        #expect(TextGCode.producedDate("2999-01-01 at 10:00:00 UTC") == nil)
        #expect(TextGCode.producedDate("yesterday") == nil)
    }
}
