import Foundation

/// Zero-polling folder watcher powered by Darwin `DispatchSourceFileSystemObject`.
@MainActor
final class FolderWatcher {
    private struct ActiveWatch {
        let url: URL
        let fd: Int32
        let source: DispatchSourceFileSystemObject
        var knownFileNames: Set<String>
    }

    private var watches: [String: ActiveWatch] = [:]
    var onNewFilesDetected: (([URL]) -> Void)?

    private static let ignoredExtensions: Set<String> = [
        "crdownload", "download", "part", "tmp", "partial", "opdownload"
    ]

    func updateWatchedPaths(_ paths: [String]) {
        let normalizedTarget = Set(paths.map { ($0 as NSString).expandingTildeInPath })
        let currentKeys = Set(watches.keys)

        // Stop removed paths
        for removed in currentKeys.subtracting(normalizedTarget) {
            stopWatching(path: removed)
        }

        // Start added paths
        for added in normalizedTarget.subtracting(currentKeys) {
            startWatching(path: added)
        }
    }

    func stopAll() {
        for path in Array(watches.keys) {
            stopWatching(path: path)
        }
    }

    private func startWatching(path: String) {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return
        }

        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let initialFiles = Self.snapshotFileNames(in: url)
        // Dispatch directly on `.main` so Swift 6 @MainActor executor checks always match
        // and no background thread assertion trap can occur when watched folders change.
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename],
            queue: DispatchQueue.main
        )

        source.setEventHandler { [weak self] in
            self?.handleDirectoryChanged(path: path)
        }

        source.setCancelHandler {
            close(fd)
        }

        watches[path] = ActiveWatch(url: url, fd: fd, source: source, knownFileNames: initialFiles)
        source.resume()
    }

    private func stopWatching(path: String) {
        guard let watch = watches.removeValue(forKey: path) else { return }
        watch.source.cancel()
    }

    private func handleDirectoryChanged(path: String) {
        guard var watch = watches[path] else { return }
        let current = Self.snapshotFileNames(in: watch.url)
        let addedNames = current.subtracting(watch.knownFileNames)
        watch.knownFileNames = current
        watches[path] = watch

        let candidateURLs = addedNames.compactMap { name -> URL? in
            if name.hasPrefix(".") { return nil }
            let url = watch.url.appendingPathComponent(name)
            let ext = url.pathExtension.lowercased()
            if Self.ignoredExtensions.contains(ext) { return nil }
            return url
        }

        guard !candidateURLs.isEmpty else { return }

        // Brief settle delay so browser downloads / screenshots finish writing to disk.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            let ready = candidateURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
            guard !ready.isEmpty else { return }
            self?.onNewFilesDetected?(ready)
        }
    }

    private static func snapshotFileNames(in directory: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return Set(names)
    }
}
