import Foundation
import Network
import Testing
@testable import SmartSpoolKit

/// A Flashforge stand-in on 127.0.0.1. It records every request with its body.
private final class MockFlashforge: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "mock-flashforge")
    private var listener: NWListener?
    private var reply: (status: Int, extra: String, body: String) = (200, "", #"{"code":0,"detail":{"status":"ready"}}"#)
    private var requests: [(line: String, body: String)] = []
    private(set) var port: UInt16 = 0

    init() async throws {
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
    func set(_ body: String, status: Int = 200, extra: String = "") { lock.withLock { reply = (status, extra, body) } }
    var received: [(line: String, body: String)] { lock.withLock { requests } }

    func client(secret: String = "12345678", serial: String? = "SNTEST0001") throws -> FlashforgeClient {
        try FlashforgeClient(
            printer: Printer(name: "Mock", host: "127.0.0.1:\(port)", kind: .flashforge, serialNumber: serial),
            secret: secret, timeout: 3)
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, Data())
    }

    private func receive(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self else { return }
            let buffer = buffer + (data ?? Data())
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                let length =
                    head.components(separatedBy: "\r\n").lazy
                    .first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
                if buffer.count - (end.upperBound - buffer.startIndex) >= length {
                    self.respond(connection, head, String(decoding: buffer[end.upperBound...], as: UTF8.self))
                    return
                }
            }
            if done || error != nil { connection.cancel() } else { self.receive(connection, buffer) }
        }
    }

    private func respond(_ connection: NWConnection, _ head: String, _ body: String) {
        let line = head.components(separatedBy: "\r\n")[0]
        let reply = lock.withLock {
            requests.append((line, body))
            return self.reply
        }
        let response =
            "HTTP/1.1 \(reply.status) X\r\n\(reply.extra)Content-Type: application/json\r\n"
            + "Content-Length: \(reply.body.utf8.count)\r\nConnection: close\r\n\r\n" + reply.body
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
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

@Suite(.serialized) struct FlashforgeClientTests {
    @Test func readsStatusWithOnePostToDetail() async throws {
        let printer = try await MockFlashforge()
        defer { printer.stop() }
        printer.set(
            #"""
            {"code":0,"message":"Success","detail":{"status":"printing","printFileName":"Bracket.gcode",
            "printProgress":0.43,"printDuration":600,"estimatedTime":795,"estimatedRightWeight":12.4,
            "printLayer":40,"firmwareVersion":"3.1.5","name":"Adventurer 5M Pro","somethingNew":[1,2]}}
            """#)
        let client = try printer.client()
        #expect(
            try await client.status()
                == PrinterStatus(
                    state: .printing, progress: 0.43, timeRemaining: 795, timePrinting: 600, fileName: "Bracket.gcode",
                    estimatedGrams: 12.4, layer: 40))
        #expect(try await client.info() == PrinterInfo(firmware: "3.1.5", model: "Adventurer 5M Pro"))

        // Reading is all it can do: one path, carrying the credentials in the body.
        #expect(printer.received.map(\.line) == ["POST /detail HTTP/1.1", "POST /detail HTTP/1.1"])
        let sent = try JSONSerialization.jsonObject(with: Data(printer.received[0].body.utf8)) as? [String: String]
        #expect(sent == ["serialNumber": "SNTEST0001", "checkCode": "12345678"])
    }

    @Test func toleratesMissingAndOddlyTypedFields() {
        let status = FlashforgeClient.status(from: [
            "status": "pause", "printDuration": "90", "printProgress": 7, "estimatedRightWeight": -1,
            "printFileName": "  ", "estimatedTime": "soon", "printLayer": Double.nan,
        ])
        #expect(status == PrinterStatus(state: .paused, progress: 1, timePrinting: 90))
    }

    @Test func mapsEveryKnownState() {
        let expected: [String: PrinterState] = [
            "ready": .ready, "printing": .printing, "pause": .paused, "paused": .paused, "pausing": .paused,
            "completed": .finished, "cancel": .stopped, "error": .error, "busy": .busy, "heating": .busy,
            "calibrate_doing": .busy, "canceling": .busy, "something_new": .unknown, "": .unknown,
        ]
        for (text, state) in expected { #expect(FlashforgeClient.state(text) == state, "\(text)") }
    }

    @Test func explainsRefusals() async throws {
        let printer = try await MockFlashforge()
        defer { printer.stop() }
        let client = try printer.client()
        let replies: [(String, PrinterError)] = [
            (#"{"code":1,"message":"SN is different"}"#, .wrongSerialOrCheckCode),
            (#"{"code":-2,"message":"lan only"}"#, .lanModeOff),
            (#"{"code":-1,"message":"bad"}"#, .badResponse(-1)),
            ("<html>router</html>", .notFlashforge),
            (#"{"ok":true}"#, .notFlashforge),
            (#"{"code":0,"detail":{}}"#, .notFlashforge),
        ]
        for (body, error) in replies {
            printer.set(body)
            await expectError(error) { _ = try await client.status() }
        }
        printer.set("", status: 500)
        await expectError(.badResponse(500)) { _ = try await client.status() }
    }

    @Test func neverFollowsARedirectWithTheCheckCode() async throws {
        let target = try await MockFlashforge()
        let printer = try await MockFlashforge()
        defer {
            target.stop()
            printer.stop()
        }
        printer.set("", status: 307, extra: "Location: http://127.0.0.1:\(target.port)/detail\r\n")
        let client = try printer.client()
        await expectError(.badResponse(307)) { _ = try await client.status() }
        #expect(target.received.isEmpty)
    }

    @Test func needsSerialNumberAndCheckCode() async throws {
        let printer = try await MockFlashforge()
        defer { printer.stop() }
        #expect(throws: PrinterError.missingSerialNumber) { try printer.client(serial: "  ") }
        #expect(throws: PrinterError.missingCheckCode) { try printer.client(secret: "") }
        #expect(throws: PrinterError.invalidAddress) {
            try FlashforgeClient(
                printer: Printer(host: "https://printer.local", kind: .flashforge, serialNumber: "SN1"), secret: "1")
        }
    }

    @Test func offlinePrinterSaysSo() async throws {
        let printer = try await MockFlashforge()
        let client = try printer.client()
        printer.stop()
        try await Task.sleep(for: .milliseconds(100))
        await expectError(.unreachable) { _ = try await client.status() }
    }

    @Test func printersSavedBeforeThisStayPrusa() throws {
        let old = #"{"id":"00000000-0000-0000-0000-000000000001","name":"MK4","host":"mk4.local","#
            + #""authentication":"password","username":"maker","model":"","notes":""}"#
        let printer = try JSONDecoder().decode(Printer.self, from: Data(old.utf8))
        #expect(printer.connection == .prusaLink)
        #expect(try printer.client(secret: "x") is PrusaLinkClient)
    }
}

/// The tracker and observer together, as the app runs them.
private struct Watch {
    var tracker = FlashforgeJobTracker()
    var observer = PrintObserver()
    var time = Date(timeIntervalSince1970: 1_800_000_000)

    mutating func see(_ state: PrinterState, _ file: String? = "a.gcode", _ duration: Int? = nil, after seconds: Int = 15)
        -> [PrinterEvent]
    {
        time += Double(seconds)
        let status = PrinterStatus(state: state, timePrinting: duration, fileName: file)
        var events: [PrinterEvent] = []
        var next = observer.observe(tracker.identify(status, at: time))
        while let event = next {
            events.append(event)
            next = observer.observe(tracker.identify(status, at: time))
        }
        return events
    }
}

private func kind(_ events: [PrinterEvent]) -> [String] {
    events.map {
        switch $0 {
        case .started(_, let name): "started \(name ?? "?")"
        case .finished(_, let name): "finished \(name ?? "?")"
        case .stopped(_, let name): "stopped \(name ?? "?")"
        case .failed(_, let name): "failed \(name ?? "?")"
        case .ambiguous(_, let name): "ambiguous \(name ?? "?")"
        }
    }
}

struct FlashforgeTrackingTests {
    @Test func aNormalPrintStartsAndFinishesOnce() {
        var watch = Watch()
        var events: [PrinterEvent] = []
        events += watch.see(.ready, nil)
        events += watch.see(.busy, "a.gcode", 0)  // heating
        events += watch.see(.printing, "a.gcode", 5)
        events += watch.see(.paused, "a.gcode", 20)
        events += watch.see(.printing, "a.gcode", 30)
        for _ in 0..<3 { events += watch.see(.finished, "a.gcode", 45) }
        events += watch.see(.ready, nil)
        #expect(kind(events) == ["started a.gcode", "finished a.gcode"])
    }

    @Test func aCancelledPrintIsStoppedOrElseAmbiguous() {
        var watch = Watch()
        var events = watch.see(.printing, "a.gcode", 5)
        events += watch.see(.busy, "a.gcode", 20)  // canceling
        events += watch.see(.stopped, "a.gcode", 0)
        #expect(kind(events) == ["started a.gcode", "stopped a.gcode"])

        var missed = Watch()
        var more = missed.see(.printing, "a.gcode", 5)
        more += missed.see(.ready, nil)
        #expect(kind(more) == ["started a.gcode", "ambiguous a.gcode"])
    }

    @Test func aPrintNeverSeenRunningIsNotClaimed() {
        var watch = Watch()
        #expect(watch.see(.finished, "a.gcode", 500).isEmpty)
        #expect(watch.see(.ready, nil).isEmpty)
    }

    @Test func heatingNeverStartsAPrint() {
        var watch = Watch()
        #expect(watch.see(.busy, "a.gcode", 0).isEmpty)
        _ = watch.see(.printing, "a.gcode", 5)
        _ = watch.see(.finished, "a.gcode", 45)
        #expect(watch.see(.busy, "a.gcode", 0).isEmpty)
    }

    @Test func printingTheSameFileAgainIsANewPrint() {
        var watch = Watch()
        let first = watch.see(.printing, "a.gcode", 5) + watch.see(.finished, "a.gcode", 45)
        let second = watch.see(.printing, "a.gcode", 3) + watch.see(.finished, "a.gcode", 45)
        #expect(kind(first) == kind(second))
        #expect(first != second, "the two prints must have different numbers")
    }

    @Test func aFinishMissedWhileClosedIsAmbiguousNotAssumed() {
        var watch = Watch()
        _ = watch.see(.printing, "a.gcode", 500)
        // Hours later the same file is printing again, barely started.
        #expect(kind(watch.see(.printing, "a.gcode", 30, after: 36_000)) == ["ambiguous a.gcode", "started a.gcode"])

        var other = Watch()
        _ = other.see(.printing, "a.gcode", 500)
        #expect(kind(other.see(.finished, "b.gcode", 90, after: 36_000)) == ["ambiguous a.gcode"])
    }

    @Test func aLongSilenceDuringOnePrintKeepsIt() {
        var watch = Watch()
        _ = watch.see(.printing, "a.gcode", 500)
        #expect(watch.see(.printing, "a.gcode", 7_600, after: 7_200).isEmpty)
        #expect(kind(watch.see(.finished, "a.gcode", 9_000, after: 7_200)) == ["finished a.gcode"])

        var paused = Watch()
        _ = paused.see(.printing, "a.gcode", 500)
        #expect(paused.see(.paused, "a.gcode", 520, after: 7_200).isEmpty)
    }

    @Test func survivesARestartOfTheApp() throws {
        var watch = Watch()
        _ = watch.see(.printing, "a.gcode", 100)
        watch.tracker = try JSONDecoder().decode(
            FlashforgeJobTracker.self, from: JSONEncoder().encode(watch.tracker))
        watch.observer = try JSONDecoder().decode(PrintObserver.self, from: JSONEncoder().encode(watch.observer))
        #expect(kind(watch.see(.finished, "a.gcode", 160, after: 60)) == ["finished a.gcode"])
    }

    private struct Physical {
        var file: String
        var start: Int
        var end: Int
        var clearedAt: Int
        var completes: Bool
    }

    /// Random days of printing, polled at random moments with long gaps. Whatever is missed, SmartSpool must
    /// never report more finishes of a file than really happened. When every print has its own name, it must
    /// report exactly the prints it saw both running and finished.
    @Test(arguments: [false, true]) func neverReportsMoreFinishesThanHappened(uniqueNames: Bool) {
        var random = SplitMix64(state: 2026)
        var finishesSeen = 0
        // Completed prints that a poll saw both running and finished, the most that could be reported.
        var observable = 0
        for trial in 0..<3_000 {
            var prints: [Physical] = []
            var clock = 100
            for _ in 0..<Int.random(in: 1...6, using: &random) {
                let start = clock + Int.random(in: 0...2_000, using: &random)
                let end = start + Int.random(in: 30...5_000, using: &random)
                let clearedAt = end + Int.random(in: 1...4_000, using: &random)
                prints.append(
                    Physical(
                        file: uniqueNames ? "p\(prints.count).gcode" : ["a.gcode", "b.gcode"].randomElement(using: &random)!,
                        start: start, end: end,
                        clearedAt: clearedAt, completes: Bool.random(using: &random)))
                clock = clearedAt
            }

            var watch = Watch()
            var events: [PrinterEvent] = []
            var now = 0
            var seenRunning: Set<Int> = []
            var seenDone: Set<Int> = []
            while now < clock + 100 {
                let step =
                    Int.random(in: 0...9, using: &random) == 0
                    ? Int.random(in: 600...9_000, using: &random) : Int.random(in: 5...120, using: &random)
                now += step
                if let index = prints.firstIndex(where: { now >= $0.start && now < $0.clearedAt }) {
                    let print = prints[index]
                    if now < print.end { seenRunning.insert(index) } else { seenDone.insert(index) }
                    if now < print.end {
                        events += watch.see(.printing, print.file, now - print.start, after: step)
                    } else {
                        events += watch.see(
                            print.completes ? .finished : .stopped, print.file, print.end - print.start, after: step)
                    }
                } else {
                    events += watch.see(.ready, nil, after: step)
                }
            }

            var finished: [Int] = []
            for file in Set(prints.map(\.file)) {
                let reported = events.compactMap { event -> Int? in
                    if case .finished(let id, let name) = event, name == file { id } else { nil }
                }
                finished += reported
                let happened = prints.count { $0.file == file && $0.completes }
                #expect(reported.count <= happened, "trial \(trial): \(file)")
            }
            #expect(Set(finished).count == finished.count, "trial \(trial): a print finished twice")
            let seen = seenRunning.intersection(seenDone).filter { prints[$0].completes }
            observable += seen.count
            if uniqueNames {
                let names = events.compactMap { if case .finished(_, let name) = $0 { name } else { nil } }
                #expect(names.sorted() == seen.map { prints[$0].file }.sorted(), "trial \(trial)")
            }
            finishesSeen += finished.count
        }
        // Guards against the check passing because nothing was ever reported.
        print("flashforge finishes reported: \(finishesSeen) of \(observable) observable")
        #expect(observable > 500)
        #expect(finishesSeen * 10 >= observable * 9)
    }
}

/// From a printer's status to filament actually deducted, for a print the slicer never reported.
struct FlashforgeReportTests {
    private let printer = Printer(name: "5M Pro", host: "printer.local", kind: .flashforge, serialNumber: "SN1")

    private func status(_ state: PrinterState, progress: Double? = nil, duration: Int = 60, grams: Double? = 12.4)
        -> PrinterStatus
    {
        PrinterStatus(
            state: state, progress: progress, timePrinting: duration, fileName: "Bracket.3mf", estimatedGrams: grams)
    }

    private func spool(in store: InventoryStore) async throws -> Spool {
        try await store.addSpool(NewSpool(pla()))
    }

    @Test func aFinishedPrintIsRecordedOnce() async throws {
        let store = try InventoryStore(url: nil)
        let spool = try await spool(in: store)
        var log = PrinterLog()
        let start = Date()
        log.record(status(.printing, progress: 0.2), from: printer, at: start)
        log.record(status(.finished, progress: 1, duration: 120), from: printer, at: start + 60)
        let report = try #require(log.suggestions.first)
        #expect(log.suggestions.count == 1)
        #expect(report.kind == .finished)
        #expect(report.estimatedGrams == 12.4)
        #expect(PrintMatching.openPrint(for: report, in: try await store.snapshot()) == nil)

        var job = PrintJob(name: PrintMatching.printName(report.fileName ?? ""), metadata: SliceMetadata(tools: []))
        job.id = UUID()
        for _ in 0..<2 {
            try await store.recordPrint(
                job, spoolID: spool.id, grams: Grams(12.4), completed: true, printerID: report.printerID,
                printerJobID: report.jobID)
        }
        let snapshot = try await store.snapshot()
        #expect(snapshot.executions.count == 1)
        #expect(snapshot.remaining(spool.id) == Grams(987.6))
        #expect(PrintMatching.reports(log.suggestions, after: snapshot.executions[0], job: job).isEmpty)
        // Were the same report to come back, it is recognised.
        #expect(PrintMatching.alreadyRecorded(for: report, in: snapshot)?.id == snapshot.executions[0].id)
    }

    @Test func aStoppedPrintWaitsForTheAmountActuallyUsed() async throws {
        let store = try InventoryStore(url: nil)
        let spool = try await spool(in: store)
        var log = PrinterLog()
        let start = Date()
        log.record(status(.printing, progress: 0.43), from: printer, at: start)
        // A cancelled printer may already read zero; what was seen while printing is kept.
        log.record(status(.stopped, progress: 0, duration: 0, grams: nil), from: printer, at: start + 60)
        let report = try #require(log.suggestions.first)
        #expect(report.kind == .stopped)
        #expect(report.progress == 0.43)
        #expect(report.estimatedGrams == 12.4)

        var job = PrintJob(name: "Bracket", metadata: SliceMetadata(tools: []))
        job.id = UUID()
        let recorded = try await store.recordPrint(
            job, spoolID: spool.id, grams: .zero, completed: false, printerID: report.printerID,
            printerJobID: report.jobID)
        let execution = try #require(recorded)
        var snapshot = try await store.snapshot()
        #expect(snapshot.remaining(spool.id) == Grams(1000), "adding the job deducts nothing")
        #expect(PrintMatching.openPrint(for: report, in: snapshot)?.id == execution.id)

        try await store.finish(
            execution.id, as: .canceled,
            consumption: [Consumption(tool: 0, spoolID: spool.id, grams: Grams(5), basis: .declared)])
        snapshot = try await store.snapshot()
        #expect(snapshot.remaining(spool.id) == Grams(995))
    }

    @Test func aReportIsNotRecordedAsNewWhileAJobOfThatNameIsWaiting() async throws {
        let store = try InventoryStore(url: nil)
        let spool = try await spool(in: store)
        var log = PrinterLog()
        let start = Date() - 3_600
        log.record(status(.printing), from: printer, at: start)
        log.record(status(.finished, duration: 120), from: printer, at: start + 60)
        let report = try #require(log.suggestions.first)
        #expect(PrintMatching.canRecordAsNew(report, in: try await store.snapshot()))

        // Imported after the report arrived, so it is not matched, but it may well be this print.
        let job = PrintJob(name: "bracket", metadata: SliceMetadata(tools: []))
        try await store.recordPrint(job, spoolID: spool.id, grams: Grams(12.4), completed: false)
        var snapshot = try await store.snapshot()
        #expect(!PrintMatching.canRecordAsNew(report, in: snapshot))

        // Once a report's own print is recorded it cannot be recorded again.
        let other = try InventoryStore(url: nil)
        let second = try await self.spool(in: other)
        try await other.recordPrint(
            job, spoolID: second.id, grams: Grams(12.4), completed: true, printerID: report.printerID,
            printerJobID: report.jobID)
        snapshot = try await other.snapshot()
        #expect(!PrintMatching.canRecordAsNew(report, in: snapshot))
    }

    @Test func theLogSurvivesARestartAndReadsOlderState() throws {
        var log = PrinterLog()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        log.record(status(.printing), from: printer, at: start)
        var restored = try JSONDecoder().decode(PrinterLog.self, from: JSONEncoder().encode(log))
        #expect(restored == log)
        restored.record(status(.finished, duration: 120), from: printer, at: start + 60)
        #expect(restored.suggestions.map(\.kind) == [.finished])

        // Written by the version before Flashforge: no trackers and no estimates.
        let old = #"{"observers":[],"suggestions":[{"id":"00000000-0000-0000-0000-000000000001","#
            + #""printerID":"00000000-0000-0000-0000-000000000002","jobID":7,"fileName":"a.gcode","#
            + #""kind":"finished","date":800000000}]}"#
        #expect(try JSONDecoder().decode(PrinterLog.self, from: Data(old.utf8)).suggestions.map(\.jobID) == [7])

        restored.forget(printer.id)
        #expect(restored.suggestions.isEmpty)
    }
}

struct OrcaFlashforgeFileTests {
    /// Sliced by Orca-Flashforge 1.6.1 for an Adventurer 5M Pro, from a 20 mm cube.
    @Test(arguments: ["orca-flashforge-1.6.1-5mpro.gcode", "orca-flashforge-1.6.1-5mpro.gcode.3mf"])
    func readsARealSlice(_ name: String) throws {
        let slice = try SliceReader.read(url: fixture(name))
        let metadata = slice.metadata
        #expect(metadata.slicerName == "Orca-Flashforge")
        #expect(metadata.slicerVersion == "1.6.1")
        #expect(metadata.printerModel == "Flashforge Adventurer 5M Pro")
        #expect(metadata.estimatedSeconds == 704)
        #expect(metadata.tools.count == 1)
        #expect(metadata.tools.first?.grams == Grams(3.70))
        #expect(metadata.tools.first?.material == "PLA")
        #expect(metadata.tools.first?.colorHex == "#F2754E")
        #expect(metadata.warnings.isEmpty, "\(metadata.warnings)")
        #expect(slice.job(source: .file).name == "orca-flashforge-1.6.1-5mpro")
    }

    /// Larger than any spreadsheet entry may be; the amounts are at the two ends.
    @Test func aVeryLargePlateStillOpens() throws {
        let gcode =
            "; generated by Orca-Flashforge 1.6.1 on 2026-12-25 at 03:01:35\n"
            + String(repeating: "G1 X100.000 Y100.000 E0.01000\n", count: 2_500_000)
            + "; filament used [g] = 812.50\n"
        #expect(gcode.utf8.count > 64 << 20)
        // The second entry of a test archive is stored uncompressed, which keeps this test quick.
        let archive = makeZip(
            [("Metadata/slice_info.config", "x"), ("Metadata/plate_1.gcode", gcode)], checksums: false)
        let slice = try SliceReader.read(url: writeFile(archive, "big.gcode.3mf"))
        #expect(slice.metadata.slicerName == "Orca-Flashforge")
        #expect(slice.metadata.tools.first?.grams == Grams(812.5))
        #expect(slice.metadata.warnings.isEmpty, "\(slice.metadata.warnings)")
    }

    @Test func severalPlatesAreSeveralPrints() throws {
        let archive = makeZip([("Metadata/plate_1.gcode", "; x"), ("Metadata/plate_2.gcode", "; y")])
        let url = try writeFile(archive, "two.gcode.3mf")
        #expect {
            try SliceReader.read(url: url)
        } throws: { $0.localizedDescription.contains("2 sliced plates") }
    }

    @Test func aDamagedSlicedFileSaysSo() throws {
        let whole = try Data(contentsOf: fixture("orca-flashforge-1.6.1-5mpro.gcode.3mf"))
        for length in [4, 100, whole.count / 2, whole.count - 10] {
            let url = try writeFile(Data(whole.prefix(length)), "cut.gcode.3mf")
            #expect(throws: ImportError.self) { try SliceReader.read(url: url) }
        }
    }

    @Test func printerNamesMatchImportedJobs() {
        for name in ["Bracket.gcode", "Bracket.3mf", "Bracket.gcode.3mf", "bracket.GCODE", "Bracket.gx"] {
            #expect(PrintMatching.stem(name) == "bracket", "\(name)")
        }
    }
}
