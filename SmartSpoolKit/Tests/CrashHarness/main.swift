// Test-only. Writes to a real database until it is killed, so the tests can check what survives.
// Usage: SmartSpoolCrashHarness <database> work
//        SmartSpoolCrashHarness <database> restore <backupA> <backupB> <safety folder>
import Foundation
import SmartSpoolKit

let arguments = CommandLine.arguments
let store = try InventoryStore(url: URL(fileURLWithPath: arguments[1]))

func say(_ text: String) {
    try? FileHandle.standardOutput.write(contentsOf: Data((text + "\n").utf8))
}

if arguments[2] == "restore" {
    let safety = URL(fileURLWithPath: arguments[5], isDirectory: true)
    say("ready")
    while true {
        try await store.restore(from: URL(fileURLWithPath: arguments[3]), safetyDirectory: safety)
        try await store.restore(from: URL(fileURLWithPath: arguments[4]), safetyDirectory: safety)
    }
}

var spool = Spool()
spool.material = "PLA"
var spools: [UUID] = []
for _ in 0..<3 {
    spool.id = UUID()
    spool.code = ""
    spools.append(try await store.addSpool(NewSpool(spool)).id)
}
say("ready")
while true {
    // A three-tool print: all three deductions must appear together or not at all.
    var job = PrintJob(
        name: "crash", metadata: SliceMetadata(tools: (0..<3).map { ToolUsage(tool: $0, grams: Grams(1)) }))
    job.fileHash = UUID().uuidString
    if let execution = try await store.addJob(job).execution {
        let use = spools.enumerated().map {
            Consumption(tool: $0.offset, spoolID: $0.element, grams: Grams(1), basis: .estimated)
        }
        try await store.finish(execution.id, as: .completed, consumption: use)
        if Bool.random() {
            try await store.reopen(execution.id)
            try await store.finish(execution.id, as: .failed, consumption: use)
        }
        // Correct, delete and sometimes restore it: each must be all or nothing too.
        if Bool.random(), var change = try await store.snapshot().revision(of: execution.id) {
            change.uses[1].grams = Grams(2)
            for step in [PrintChange.edit(change), .delete] + (Bool.random() ? [.restore] : []) {
                let preview = try await store.previewCorrection(step, of: execution.id)
                try await store.applyCorrection(step, of: execution.id, expecting: preview)
            }
        }
    }
    var batch: [NewSpool] = []
    for _ in 0..<5 {
        spool.id = UUID()
        spool.code = ""
        batch.append(NewSpool(spool))
    }
    try await store.importSpools(batch, fileName: "crash.csv")
}
