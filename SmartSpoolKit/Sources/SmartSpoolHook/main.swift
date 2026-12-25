// Slicer post-processing helper (PrusaSlicer and Orca-based slicers). It reads the exported G-code and leaves a note for the app.
// It never writes to the G-code, never prints to stdout, and always exits 0:
// any other exit status would abort the user's export.
import Foundation
import SmartSpoolKit

// Even a crash or a hang must not abort the export.
for name in [SIGTRAP, SIGILL, SIGABRT, SIGSEGV, SIGBUS, SIGFPE, SIGALRM] {
    signal(name) { _ in _exit(0) }
}
alarm(120)

let environment = ProcessInfo.processInfo.environment

let root: URL? = {
    if let path = environment["SMARTSPOOL_DATA_DIR"], !path.isEmpty {
        return URL(fileURLWithPath: path, isDirectory: true)
    }
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("SmartSpool", isDirectory: true)
}()

/// Reports to stderr and to a log that never grows beyond about 64 KB.
func report(_ message: String) {
    let line = "SmartSpool: \(message.prefix(2000))\n"
    try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
    guard let root else { return }
    let url = root.appendingPathComponent("hook.log")
    var log = Data()
    if let handle = try? FileHandle(forReadingFrom: url) {
        if let size = try? handle.seekToEnd() {
            try? handle.seek(toOffset: size > 32_768 ? size - 32_768 : 0)
            log = (try? handle.read(upToCount: 32_768)) ?? Data()
        }
        try? handle.close()
    }
    log.append(Data("\(Date().ISO8601Format()) \(line)".utf8))
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try? log.write(to: url, options: .atomic)
}

func run() {
    guard let root else { return report("The application support folder could not be found.") }
    guard SlicerInbox.isEnabled(root: root) else { return }
    guard CommandLine.arguments.count > 1, let path = CommandLine.arguments.last, !path.isEmpty else {
        return report("No G-code file was given.")
    }
    do {
        var slice = try SliceReader.read(
            url: URL(fileURLWithPath: path), displayName: environment["SLIC3R_PP_OUTPUT_NAME"])
        slice.metadata.slicedAt = slice.metadata.slicedAt ?? Date()
        try SlicerInbox.deposit(slice, into: root.appendingPathComponent("Inbox", isDirectory: true))
    } catch {
        report(error.localizedDescription)
    }
}

run()
exit(0)
