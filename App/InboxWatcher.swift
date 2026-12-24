import Foundation

/// Calls `changed` whenever files appear in a folder.
final class InboxWatcher {
    private let source: any DispatchSourceFileSystemObject

    init?(directory: URL, changed: @escaping @MainActor @Sendable () -> Void) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = open(directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { @Sendable in
            MainActor.assumeIsolated { changed() }
        }
        source.setCancelHandler { @Sendable in close(descriptor) }
        source.resume()
    }

    deinit { source.cancel() }
}
