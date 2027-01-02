import AppKit
import Foundation
import ImageIO
import QuickLookThumbnailing
import ScreenCaptureKit
import UniformTypeIdentifiers

struct ShelfItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case localFile(url: URL)
        case cachedFile(url: URL, suggestedName: String)
        case webURL(url: URL, title: String?)
        case plainText(text: String)
    }

    let id: UUID
    let kind: Kind
    let addedAt: Date
    var isMissing: Bool

    init(id: UUID = UUID(), kind: Kind, addedAt: Date = Date(), isMissing: Bool = false) {
        self.id = id
        self.kind = kind
        self.addedAt = addedAt
        self.isMissing = isMissing
    }

    var fileURL: URL? {
        switch kind {
        case .localFile(let url), .cachedFile(let url, _):
            return url
        case .webURL, .plainText:
            return nil
        }
    }

    var displayName: String {
        switch kind {
        case .localFile(let url):
            return url.lastPathComponent
        case .cachedFile(_, let suggestedName):
            return suggestedName
        case .webURL(let url, let title):
            if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return title
            }
            return url.host ?? url.absoluteString
        case .plainText(let text):
            let firstLine = text
                .split(whereSeparator: \.isNewline)
                .first
                .map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return firstLine.isEmpty ? "纯文本片段" : String(firstLine.prefix(60))
        }
    }

    var subtitle: String {
        if isMissing {
            return "原文件已移动或删除"
        }
        switch kind {
        case .localFile(let url):
            return Self.describeFile(url: url, prefix: nil)
        case .cachedFile(let url, _):
            return Self.describeFile(url: url, prefix: "临时缓存")
        case .webURL(let url, _):
            return url.absoluteString
        case .plainText(let text):
            return "纯文本 · \(text.count) 字符"
        }
    }

    var dedupKey: String {
        switch kind {
        case .localFile(let url):
            return "file:\(url.standardizedFileURL.path)"
        case .cachedFile(let url, _):
            return "cache:\(url.standardizedFileURL.path)"
        case .webURL(let url, _):
            return "url:\(url.absoluteString)"
        case .plainText(let text):
            return "text:\(text)"
        }
    }

    private static func describeFile(url: URL, prefix: String?) -> String {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return "原文件已移动或删除"
        }
        let typePart: String
        if isDir.boolValue {
            typePart = "文件夹"
        } else if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
                  let size = values.fileSize {
            let formatted = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            let ext = url.pathExtension.uppercased()
            typePart = ext.isEmpty ? formatted : "\(ext) · \(formatted)"
        } else {
            typePart = url.pathExtension.isEmpty ? "文件" : url.pathExtension.uppercased()
        }
        if let prefix {
            return "\(prefix) · \(typePart)"
        }
        return typePart
    }
}

struct ShelfGroup: Identifiable, Equatable {
    let id: UUID
    var items: [ShelfItem]
    let createdAt: Date
    var isExpanded: Bool = false

    init(id: UUID = UUID(), items: [ShelfItem], createdAt: Date = Date(), isExpanded: Bool = false) {
        self.id = id
        self.items = items
        self.createdAt = createdAt
        self.isExpanded = isExpanded
    }

    var isStack: Bool { items.count > 1 }
    var hasValidItems: Bool { items.contains(where: { !$0.isMissing }) }

    var title: String {
        if items.count == 1, let first = items.first {
            return first.displayName
        }
        return "\(items.count) 个项目"
    }

    var subtitle: String {
        if items.count == 1, let first = items.first {
            return first.subtitle
        }
        if let first = items.first {
            return "\(first.displayName) 等 \(items.count) 项"
        }
        return ""
    }
}

@MainActor
final class ShelfStore: ObservableObject {
    static var cacheDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("FileShelfCache", isDirectory: true)
    }

    @Published private(set) var groups: [ShelfGroup] = []
    @Published private(set) var recentHistory: [ShelfItem] = []
    @Published var isDragTargeted: Bool = false
    @Published var removeAfterDragOut: Bool = true
    @Published var isPinned: Bool = false
    @Published var isDockedToEdge: Bool = false
    @Published var materialStyle: ShelfMaterialStyle = .crispGlass
    @Published var customActions: [CustomAction] = []
    @Published private(set) var thumbnails: [UUID: NSImage] = [:]

    private var thumbnailOrder: [UUID] = []
    private let maxThumbnailCount = 64
    private let maxHistoryCount = 10
    private var pendingCleanupURLs: Set<URL> = []

    var onItemsCountChanged: ((Int) -> Void)?
    var onLayoutSizeNeedsUpdate: (() -> Void)?

    var isEmpty: Bool { groups.isEmpty }

    var totalItemCount: Int {
        groups.reduce(0) { $0 + $1.items.count }
    }

    var allItems: [ShelfItem] {
        groups.flatMap(\.items)
    }

    // MARK: - Cache Directory Management

    static func ensureCacheDirectory() throws -> URL {
        let dir = cacheDirectory
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static func cleanupCacheDirectory() {
        let dir = cacheDirectory
        if FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    // MARK: - Batch-Grouped Mutations

    @discardableResult
    func addLocalFiles(_ urls: [URL]) -> Int {
        var newItems: [ShelfItem] = []
        var existingKeys = allDedupKeys()

        for rawURL in urls {
            guard rawURL.isFileURL else { continue }
            let standardized = rawURL.standardizedFileURL
            let item = ShelfItem(
                kind: .localFile(url: standardized),
                isMissing: !FileManager.default.fileExists(atPath: standardized.path)
            )
            if existingKeys.insert(item.dedupKey).inserted {
                newItems.append(item)
            }
        }

        guard !newItems.isEmpty else { return 0 }
        insertNewGroup(items: newItems)
        return newItems.count
    }

    @discardableResult
    func addCachedFile(at tempURL: URL, suggestedName: String? = nil, intoBatchGroupID batchGroupID: UUID? = nil) -> Bool {
        let standardized = tempURL.standardizedFileURL
        let name = suggestedName?.isEmpty == false ? suggestedName! : standardized.lastPathComponent
        let item = ShelfItem(
            kind: .cachedFile(url: standardized, suggestedName: name),
            isMissing: !FileManager.default.fileExists(atPath: standardized.path)
        )
        guard !allDedupKeys().contains(item.dedupKey) else { return false }

        if let batchGroupID, let idx = groups.firstIndex(where: { $0.id == batchGroupID }) {
            groups[idx].items.append(item)
            generateThumbnailIfNeeded(for: item)
            notifyStructureChanged()
            return true
        }

        let groupID = batchGroupID ?? UUID()
        insertNewGroup(id: groupID, items: [item])
        return true
    }

    @discardableResult
    func addCachedImageData(_ data: Data, preferredExtension: String = "png", suggestedName: String? = nil) -> Bool {
        do {
            let dir = try Self.ensureCacheDirectory()
            let ext = preferredExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let finalExt = ext.isEmpty ? "png" : ext.lowercased()
            let shortID = String(UUID().uuidString.prefix(8)).lowercased()
            let fileName = "image-\(shortID).\(finalExt)"
            let destURL = dir.appendingPathComponent(fileName)
            try data.write(to: destURL, options: .atomic)
            let displayName = suggestedName ?? fileName
            return addCachedFile(at: destURL, suggestedName: displayName)
        } catch {
            return false
        }
    }

    @discardableResult
    func addWebURL(_ url: URL, title: String? = nil) -> Bool {
        let item = ShelfItem(kind: .webURL(url: url, title: title))
        guard !allDedupKeys().contains(item.dedupKey) else { return false }
        insertNewGroup(items: [item])
        return true
    }

    @discardableResult
    func addPlainText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let item = ShelfItem(kind: .plainText(text: text))
        guard !allDedupKeys().contains(item.dedupKey) else { return false }
        insertNewGroup(items: [item])
        return true
    }

    @discardableResult
    func importFromPasteboard(_ pasteboard: NSPasteboard) -> Int {
        if let fileURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !fileURLs.isEmpty {
            return addLocalFiles(fileURLs)
        }

        if let pngData = pasteboard.data(forType: .png) {
            return addCachedImageData(pngData, preferredExtension: "png") ? 1 : 0
        }
        if let tiffData = pasteboard.data(forType: .tiff),
           let bitmap = NSBitmapImageRep(data: tiffData),
           let pngData = bitmap.representation(using: .png, properties: [:]) {
            return addCachedImageData(pngData, preferredExtension: "png") ? 1 : 0
        }

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
           let webURL = urls.first(where: { !$0.isFileURL && ($0.scheme == "http" || $0.scheme == "https") }) {
            let title = pasteboard.string(forType: NSPasteboard.PasteboardType("public.url-name"))
            return addWebURL(webURL, title: title) ? 1 : 0
        }

        if let text = pasteboard.string(forType: .string) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = URL(string: trimmed),
               let scheme = url.scheme?.lowercased(),
               (scheme == "http" || scheme == "https"),
               url.host != nil,
               !trimmed.contains(where: \.isWhitespace) {
                return addWebURL(url) ? 1 : 0
            }
            return addPlainText(text) ? 1 : 0
        }

        return 0
    }

    // MARK: - Native ScreenCaptureKit Screenshot & Pre-Warmed Freeze-Frame Capture

    private struct CachedDisplayFilter: @unchecked Sendable {
        let displayID: CGDirectDisplayID
        let filter: SCContentFilter
        let width: Int
        let height: Int
    }

    private actor DisplayFilterCache {
        private var filters: [CachedDisplayFilter] = []
        func get() -> [CachedDisplayFilter] { filters }
        func set(_ newFilters: [CachedDisplayFilter]) { filters = newFilters }
    }

    private nonisolated static let displayFilterCache = DisplayFilterCache()

    private nonisolated static func screenScalesByDisplayID() async -> [CGDirectDisplayID: CGFloat] {
        await MainActor.run {
            var map: [CGDirectDisplayID: CGFloat] = [:]
            for screen in NSScreen.screens {
                if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                    map[num.uint32Value] = screen.backingScaleFactor
                }
            }
            return map
        }
    }

    /// Pre-warms ScreenCaptureKit display filters so pressing `⇧⌘S` skips SCShareableContent
    /// enumeration IPC (~150-250ms saved) and freezes open submenus/Control Center instantaneously.
    nonisolated static func prewarmScreenshotFilters() {
        Task.detached(priority: .utility) {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
                return
            }
            let scales = await screenScalesByDisplayID()
            let filters = content.displays.map { display in
                let scale = scales[display.displayID] ?? 2.0
                return CachedDisplayFilter(
                    displayID: display.displayID,
                    filter: SCContentFilter(display: display, excludingWindows: []),
                    width: max(1, Int((display.frame.width * scale).rounded())),
                    height: max(1, Int((display.frame.height * scale).rounded()))
                )
            }
            await displayFilterCache.set(filters)
        }
    }

    nonisolated static func captureFrozenDisplays() async -> [CGDirectDisplayID: CGImage] {
        var targets = await displayFilterCache.get()
        if targets.isEmpty {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
                return [:]
            }
            let scales = await screenScalesByDisplayID()
            targets = content.displays.map { display in
                let scale = scales[display.displayID] ?? 2.0
                return CachedDisplayFilter(
                    displayID: display.displayID,
                    filter: SCContentFilter(display: display, excludingWindows: []),
                    width: max(1, Int((display.frame.width * scale).rounded())),
                    height: max(1, Int((display.frame.height * scale).rounded()))
                )
            }
            await displayFilterCache.set(targets)
        }

        var snapshots: [CGDirectDisplayID: CGImage] = [:]
        for target in targets {
            let config = SCStreamConfiguration()
            config.width = target.width
            config.height = target.height
            config.showsCursor = false
            if let img = try? await SCScreenshotManager.captureImage(contentFilter: target.filter, configuration: config) {
                snapshots[target.displayID] = img
            }
        }
        return snapshots
    }

    func captureScreenshot(
        target: ScreenshotCaptureTarget,
        copyToClipboard: Bool,
        onComplete: @escaping @MainActor (Bool) -> Void
    ) {
        guard let cacheDir = try? Self.ensureCacheDirectory() else {
            onComplete(false)
            return
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let timestamp = formatter.string(from: Date())
        let shortID = String(UUID().uuidString.prefix(4)).lowercased()
        let displayName = "Screenshot-\(timestamp).png"
        let destURL = cacheDir.appendingPathComponent("Screenshot-\(timestamp)-\(shortID).png")

        Task { [weak self] in
            var captured = false

            switch target {
            case .frozenImage(let cgImage):
                captured = Self.writePNG(cgImage: cgImage, to: destURL)

            default:
                if case .delayed3s = target {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                }
                if let cgImage = try? await Self.captureCGImage(target: target) {
                    captured = Self.writePNG(cgImage: cgImage, to: destURL)
                }
                if !captured, case .window(_, let fallback) = target, let fallback {
                    captured = Self.writePNG(cgImage: fallback, to: destURL)
                }
                if !captured {
                    captured = await Self.runInteractiveFallback(target: target, destURL: destURL)
                }
            }

            await MainActor.run { [weak self] in
                if captured {
                    if copyToClipboard, let image = NSImage(contentsOf: destURL) {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.writeObjects([image])
                    }
                    self?.addCachedFile(at: destURL, suggestedName: displayName)
                }
                onComplete(captured)
            }
        }
    }

    private nonisolated static func captureCGImage(target: ScreenshotCaptureTarget) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let scale = await MainActor.run { NSScreen.main?.backingScaleFactor ?? 2.0 }

        switch target {
        case .frozenImage(let cgImage):
            return cgImage

        case .rect(let cgRect):
            let display = content.displays.first(where: { $0.frame.intersects(cgRect) })
                ?? content.displays.first
            guard let display else {
                throw NSError(domain: "FileShelf.Screenshot", code: 1)
            }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(
                x: cgRect.origin.x - display.frame.origin.x,
                y: cgRect.origin.y - display.frame.origin.y,
                width: cgRect.width,
                height: cgRect.height
            )
            config.width = max(1, Int((cgRect.width * scale).rounded()))
            config.height = max(1, Int((cgRect.height * scale).rounded()))
            config.showsCursor = false
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

        case .window(let windowID, _):
            guard let scWindow = content.windows.first(where: { $0.windowID == windowID }) else {
                throw NSError(domain: "FileShelf.Screenshot", code: 2)
            }
            let scales = await screenScalesByDisplayID()
            let winDisplay = content.displays.first(where: { $0.frame.intersects(scWindow.frame) })
            let winScale = winDisplay.flatMap { scales[$0.displayID] } ?? scale

            let filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let config = SCStreamConfiguration()
            config.width = max(1, Int((scWindow.frame.width * winScale).rounded()))
            config.height = max(1, Int((scWindow.frame.height * winScale).rounded()))
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

        case .fullscreen, .delayed3s:
            guard let display = content.displays.first else {
                throw NSError(domain: "FileShelf.Screenshot", code: 3)
            }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.width = max(1, Int((display.frame.width * scale).rounded()))
            config.height = max(1, Int((display.frame.height * scale).rounded()))
            config.showsCursor = false
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
    }

    private nonisolated static func writePNG(cgImage: CGImage, to url: URL) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return false
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        return CGImageDestinationFinalize(dest)
    }

    private nonisolated static func runInteractiveFallback(target: ScreenshotCaptureTarget, destURL: URL) async -> Bool {
        let args: [String]
        switch target {
        case .window:
            args = ["-i", "-W", "-t", "png", destURL.path]
        default:
            args = ["-i", "-t", "png", destURL.path]
        }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                process.arguments = args
                var ok = false
                do {
                    try process.run()
                    process.waitUntilExit()
                    if process.terminationStatus == 0,
                       let attrs = try? FileManager.default.attributesOfItem(atPath: destURL.path),
                       let size = attrs[.size] as? NSNumber,
                       size.intValue > 0 {
                        ok = true
                    }
                } catch {}
                if !ok {
                    try? FileManager.default.removeItem(at: destURL)
                }
                continuation.resume(returning: ok)
            }
        }
    }

    // MARK: - Removal & Expansion

    func toggleExpanded(groupID: UUID) {
        guard let idx = groups.firstIndex(where: { $0.id == groupID }),
              groups[idx].items.count > 1 else { return }
        groups[idx].isExpanded.toggle()
        onLayoutSizeNeedsUpdate?()
    }

    func removeGroup(id: UUID) {
        guard let group = groups.first(where: { $0.id == id }) else { return }
        let ids = Set(group.items.map(\.id))
        remove(itemIDs: ids, deferFileDeletion: false)
    }

    func remove(itemIDs: Set<UUID>, deferFileDeletion: Bool = false, recordInHistory: Bool = true) {
        guard !itemIDs.isEmpty else { return }

        var removedItems: [ShelfItem] = []
        for groupIndex in groups.indices {
            let removed = groups[groupIndex].items.filter { itemIDs.contains($0.id) }
            removedItems.append(contentsOf: removed)
            for item in removed {
                thumbnails.removeValue(forKey: item.id)
                thumbnailOrder.removeAll { $0 == item.id }
            }
            groups[groupIndex].items.removeAll { itemIDs.contains($0.id) }
            if groups[groupIndex].items.count <= 1 {
                groups[groupIndex].isExpanded = false
            }
        }

        groups.removeAll { $0.items.isEmpty }

        for item in removedItems {
            if recordInHistory && !item.isMissing {
                appendToHistory(item)
            } else if case .cachedFile(let url, _) = item.kind {
                if deferFileDeletion {
                    scheduleDeferredDeletion(of: url)
                } else {
                    pendingCleanupURLs.remove(url)
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }

        notifyStructureChanged()
    }

    func remove(itemID: UUID) {
        remove(itemIDs: [itemID], deferFileDeletion: false, recordInHistory: true)
    }

    func clearAll(recordInHistory: Bool = true) {
        let allIDs = Set(groups.flatMap { $0.items.map(\.id) })
        remove(itemIDs: allIDs, deferFileDeletion: false, recordInHistory: recordInHistory)
        if !recordInHistory {
            clearHistory(immediate: true)
            for url in pendingCleanupURLs {
                try? FileManager.default.removeItem(at: url)
            }
            pendingCleanupURLs.removeAll()
            Self.cleanupCacheDirectory()
        }
    }

    func restoreFromHistory(id: UUID) {
        guard let idx = recentHistory.firstIndex(where: { $0.id == id }) else { return }
        var item = recentHistory.remove(at: idx)
        if let url = item.fileURL {
            pendingCleanupURLs.remove(url)
            item.isMissing = !FileManager.default.fileExists(atPath: url.path)
        }
        guard !allDedupKeys().contains(item.dedupKey) else { return }
        insertNewGroup(items: [item])
    }

    func clearHistory(immediate: Bool = false) {
        for item in recentHistory {
            if case .cachedFile(let url, _) = item.kind {
                if immediate {
                    pendingCleanupURLs.remove(url)
                    try? FileManager.default.removeItem(at: url)
                } else {
                    scheduleDeferredDeletion(of: url)
                }
            }
        }
        recentHistory.removeAll()
    }

    @discardableResult
    func renameItem(id: UUID, newFileName: String) -> Bool {
        for gIdx in groups.indices {
            guard let iIdx = groups[gIdx].items.firstIndex(where: { $0.id == id }) else { continue }
            let oldItem = groups[gIdx].items[iIdx]
            guard let oldURL = oldItem.fileURL else { return false }

            let newURL = oldURL.deletingLastPathComponent().appendingPathComponent(newFileName)
            guard newURL != oldURL else { return true }

            do {
                try FileManager.default.moveItem(at: oldURL, to: newURL)
                let newKind: ShelfItem.Kind
                switch oldItem.kind {
                case .localFile:
                    newKind = .localFile(url: newURL.standardizedFileURL)
                case .cachedFile:
                    newKind = .cachedFile(url: newURL.standardizedFileURL, suggestedName: newFileName)
                default:
                    return false
                }
                let updated = ShelfItem(id: oldItem.id, kind: newKind, addedAt: oldItem.addedAt, isMissing: false)
                groups[gIdx].items[iIdx] = updated
                generateThumbnailIfNeeded(for: updated)
                objectWillChange.send()
                return true
            } catch {
                return false
            }
        }
        return false
    }

    private func appendToHistory(_ item: ShelfItem) {
        recentHistory.removeAll { $0.dedupKey == item.dedupKey }
        recentHistory.insert(item, at: 0)
        while recentHistory.count > maxHistoryCount {
            let evicted = recentHistory.removeLast()
            if case .cachedFile(let url, _) = evicted.kind {
                scheduleDeferredDeletion(of: url)
            }
        }
    }

    func itemsForDrag(groupID: UUID, itemID: UUID?) -> [ShelfItem] {
        refreshAvailability()
        guard let group = groups.first(where: { $0.id == groupID }) else { return [] }
        if let itemID {
            return group.items.filter { $0.id == itemID && !$0.isMissing }
        }
        return group.items.filter { !$0.isMissing }
    }

    // MARK: - Availability & Thumbnails

    func refreshAvailability() {
        var changed = false
        for gIndex in groups.indices {
            for iIndex in groups[gIndex].items.indices {
                guard let url = groups[gIndex].items[iIndex].fileURL else { continue }
                let missing = !FileManager.default.fileExists(atPath: url.path)
                if groups[gIndex].items[iIndex].isMissing != missing {
                    groups[gIndex].items[iIndex].isMissing = missing
                    changed = true
                }
            }
        }
        if changed {
            objectWillChange.send()
        }
    }

    func thumbnail(for item: ShelfItem) -> NSImage {
        if let cached = thumbnails[item.id] {
            return cached
        }
        switch item.kind {
        case .localFile(let url), .cachedFile(let url, _):
            if item.isMissing {
                return NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
                    ?? NSWorkspace.shared.icon(forFile: url.path)
            }
            return NSWorkspace.shared.icon(forFile: url.path)
        case .webURL:
            return NSImage(systemSymbolName: "globe", accessibilityDescription: nil) ?? NSImage()
        case .plainText:
            return NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil) ?? NSImage()
        }
    }

    private func insertNewGroup(id: UUID = UUID(), items: [ShelfItem]) {
        let group = ShelfGroup(id: id, items: items)
        groups.insert(group, at: 0)
        for item in items {
            generateThumbnailIfNeeded(for: item)
        }
        notifyStructureChanged()
    }

    private func notifyStructureChanged() {
        onItemsCountChanged?(totalItemCount)
        onLayoutSizeNeedsUpdate?()
    }

    private func allDedupKeys() -> Set<String> {
        Set(groups.flatMap { $0.items.map(\.dedupKey) })
    }

    private func scheduleDeferredDeletion(of url: URL) {
        pendingCleanupURLs.insert(url)
        DispatchQueue.main.asyncAfter(deadline: .now() + 30.0) { [weak self] in
            guard let self else { return }
            if self.pendingCleanupURLs.remove(url) != nil {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func generateThumbnailIfNeeded(for item: ShelfItem) {
        guard let url = item.fileURL, !item.isMissing else { return }

        let size = CGSize(width: 96, height: 96)
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let itemID = item.id

        Self.requestQuickLookThumbnail(url: url, size: size, scale: scale) { [weak self] cgImage in
            Task { @MainActor [weak self] in
                let image = NSImage(cgImage: cgImage, size: size)
                self?.storeThumbnail(image, for: itemID)
            }
        }
    }

    private nonisolated static func requestQuickLookThumbnail(
        url: URL,
        size: CGSize,
        scale: CGFloat,
        onImage: @escaping @Sendable (CGImage) -> Void
    ) {
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: scale,
            representationTypes: .thumbnail
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            guard let cgImage = representation?.cgImage else { return }
            onImage(cgImage)
        }
    }

    private func storeThumbnail(_ image: NSImage, for id: UUID) {
        let exists = groups.contains { group in
            group.items.contains(where: { $0.id == id })
        }
        guard exists else { return }

        thumbnails[id] = image
        thumbnailOrder.removeAll { $0 == id }
        thumbnailOrder.append(id)

        while thumbnailOrder.count > maxThumbnailCount {
            let evicted = thumbnailOrder.removeFirst()
            thumbnails.removeValue(forKey: evicted)
        }
    }
}
