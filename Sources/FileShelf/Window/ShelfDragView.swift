import AppKit
import Foundation
import UniformTypeIdentifiers

/// Dual-purpose pasteboard writer for plain text:
/// - Writes `.string` directly for chat/text inputs (WeChat, Chrome, Notes, etc.)
/// - Provides an `.txt` file promise when dropped onto Finder.
final class PlainTextPromiseProvider: NSFilePromiseProvider, @unchecked Sendable {
    var textContent: String = ""

    override init() {
        super.init()
    }

    convenience init(text: String, delegate: NSFilePromiseProviderDelegate) {
        self.init()
        self.textContent = text
        self.fileType = UTType.plainText.identifier
        self.delegate = delegate
        self.userInfo = text
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        // Put `.string` first so text inputs / Chrome / WeChat read UTF-8 text eagerly,
        // while Finder still resolves the file promise to create a `.txt` file.
        let baseTypes = super.writableTypes(for: pasteboard).filter { $0 != .string }
        return [.string] + baseTypes
    }

    override func writingOptions(
        forType type: NSPasteboard.PasteboardType,
        pasteboard: NSPasteboard
    ) -> NSPasteboard.WritingOptions {
        if type == .string {
            return []
        }
        return super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == .string {
            return textContent
        }
        return super.pasteboardPropertyList(forType: type)
    }
}

/// Pasteboard writer for web URLs that provides both `.URL` and `.string`.
final class WebURLPasteboardWriter: NSObject, NSPasteboardWriting {
    let url: URL

    init(url: URL) {
        self.url = url
        super.init()
    }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [.URL, .string]
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        switch type {
        case .URL:
            return (url as NSURL).pasteboardPropertyList(forType: .URL)
        case .string:
            return url.absoluteString
        default:
            return nil
        }
    }
}

@MainActor
final class ShelfDragView: NSView, NSDraggingSource {
    let store: ShelfStore
    var onDragOutCompleted: ((Bool) -> Void)?

    private let promiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.fhaz.fileshelf.filepromise"
        q.qualityOfService = .userInitiated
        return q
    }()

    private let textPromiseDelegate = PlainTextPromiseDelegate()
    private var activeDraggedItemIDs: Set<UUID> = []

    init(frame: NSRect, store: ShelfStore) {
        self.store = store
        super.init(frame: frame)
        registerDragTypes()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func registerDragTypes() {
        var types: [NSPasteboard.PasteboardType] = [
            .fileURL,
            .URL,
            .string,
            .tiff,
            .png
        ]
        let promiseTypes = NSFilePromiseReceiver.readableDraggedTypes.map {
            NSPasteboard.PasteboardType($0)
        }
        types.append(contentsOf: promiseTypes)
        registerForDraggedTypes(types)
    }

    // MARK: - NSDraggingDestination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let source = sender.draggingSource as AnyObject?, source === self {
            return []
        }
        store.isDragTargeted = true
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let source = sender.draggingSource as AnyObject?, source === self {
            return []
        }
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        store.isDragTargeted = false
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let source = sender.draggingSource as AnyObject?, source === self {
            return false
        }
        return true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { store.isDragTargeted = false }
        let pasteboard = sender.draggingPasteboard

        // 1. Local file URLs first (strictly reference-only, never copy!)
        if let fileURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !fileURLs.isEmpty {
            store.addLocalFiles(fileURLs)
            return true
        }

        // 2. File promises (e.g. Photos, Safari/Chrome promised images)
        if let receivers = pasteboard.readObjects(
            forClasses: [NSFilePromiseReceiver.self],
            options: nil
        ) as? [NSFilePromiseReceiver], !receivers.isEmpty {
            if let cacheDir = try? ShelfStore.ensureCacheDirectory() {
                // Capture synchronous fallback payload in case a browser file promise fails (e.g. hotlink/timeout).
                let fallbackPNGData: Data? = pasteboard.data(forType: .png) ?? {
                    guard let tiff = pasteboard.data(forType: .tiff),
                          let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
                    return bitmap.representation(using: .png, properties: [:])
                }()
                let fallbackWebURL: URL? = (pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL])?
                    .first(where: { !$0.isFileURL && ($0.scheme == "http" || $0.scheme == "https") })
                let fallbackTitle = pasteboard.string(forType: NSPasteboard.PasteboardType("public.url-name"))

                let batchGroupID = UUID()
                let storeRef = self.store
                let queue = self.promiseQueue
                for (idx, receiver) in receivers.enumerated() {
                    let allowFallback = (idx == 0)
                    Self.receivePromisedFile(
                        receiver: receiver,
                        destination: cacheDir,
                        queue: queue
                    ) { result in
                        Task { @MainActor in
                            switch result {
                            case .success(let fileURL):
                                storeRef.addCachedFile(at: fileURL, intoBatchGroupID: batchGroupID)
                            case .failure:
                                guard allowFallback else { return }
                                if let png = fallbackPNGData {
                                    storeRef.addCachedImageData(png, preferredExtension: "png")
                                } else if let url = fallbackWebURL {
                                    storeRef.addWebURL(url, title: fallbackTitle)
                                }
                            }
                        }
                    }
                }
                return true
            }
        }

        // 3. Raw image data (e.g. browser image drags without file promise)
        if let pngData = pasteboard.data(forType: .png) {
            return store.addCachedImageData(pngData, preferredExtension: "png")
        }
        if let tiffData = pasteboard.data(forType: .tiff),
           let bitmap = NSBitmapImageRep(data: tiffData),
           let pngData = bitmap.representation(using: .png, properties: [:]) {
            return store.addCachedImageData(pngData, preferredExtension: "png")
        }

        // 4. Web URL or plain text
        return store.importFromPasteboard(pasteboard) > 0
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        store.isDragTargeted = false
    }

    // Must be `nonisolated` so Swift 6 does not inject a MainActor executor assertion
    // into the completion block invoked on the background OperationQueue.
    private nonisolated static func receivePromisedFile(
        receiver: NSFilePromiseReceiver,
        destination: URL,
        queue: OperationQueue,
        onReceived: @escaping @Sendable (Result<URL, Error>) -> Void
    ) {
        receiver.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: queue) { fileURL, error in
            if let error {
                onReceived(.failure(error))
            } else {
                onReceived(.success(fileURL))
            }
        }
    }

    // MARK: - Drag Out (NSDraggingSource)

    func startDragging(groupID: UUID, itemID: UUID?, with event: NSEvent) {
        let dragItems = store.itemsForDrag(groupID: groupID, itemID: itemID)
        guard !dragItems.isEmpty else { return }

        let baseLocation = convert(event.locationInWindow, from: nil)
        let cardSize = NSSize(width: 64, height: 64)
        var nsDraggingItems: [NSDraggingItem] = []

        let preferTextFilePromise = event.modifierFlags.contains(.option)

        for (index, item) in dragItems.enumerated() {
            guard let writer = makePasteboardWriter(for: item, preferTextFilePromise: preferTextFilePromise) else { continue }
            let draggingItem = NSDraggingItem(pasteboardWriter: writer)

            // Dropover-style stacked preview: top 3 cards slightly offset, rest collapsed behind.
            let visibleStackIndex = min(index, 2)
            let offsetX = CGFloat(visibleStackIndex) * 6
            let offsetY = -CGFloat(visibleStackIndex) * 6
            let frame = NSRect(
                x: baseLocation.x - cardSize.width / 2 + offsetX,
                y: baseLocation.y - cardSize.height / 2 + offsetY,
                width: cardSize.width,
                height: cardSize.height
            )

            let badgeCount = (index == 0 && dragItems.count > 1) ? dragItems.count : nil
            let previewImage = renderDragPreview(for: item, size: cardSize, badgeCount: badgeCount)

            if index < 3 {
                draggingItem.setDraggingFrame(frame, contents: previewImage)
            } else {
                // Collapsed behind stack so dragging 20 files never covers the screen.
                draggingItem.setDraggingFrame(
                    NSRect(origin: frame.origin, size: NSSize(width: 1, height: 1)),
                    contents: nil
                )
            }

            nsDraggingItems.append(draggingItem)
        }

        guard !nsDraggingItems.isEmpty else { return }
        activeDraggedItemIDs = Set(dragItems.map(\.id))

        let session = beginDraggingSession(with: nsDraggingItems, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .none
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        switch context {
        case .outsideApplication:
            // Strictly .copy by default so Finder never moves/deletes the user's original files.
            return .copy
        case .withinApplication:
            return []
        @unknown default:
            return .copy
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let succeeded = !operation.isEmpty
        if succeeded && store.removeAfterDragOut {
            // Defer deleting cached temp files so target apps (WeChat/Chrome/Finder)
            // finish asynchronous file reads before the temp file disappears.
            store.remove(itemIDs: activeDraggedItemIDs, deferFileDeletion: true)
        }
        activeDraggedItemIDs.removeAll()
        onDragOutCompleted?(succeeded)
    }

    // MARK: - Helpers

    private func makePasteboardWriter(for item: ShelfItem, preferTextFilePromise: Bool) -> NSPasteboardWriting? {
        switch item.kind {
        case .localFile(let url), .cachedFile(let url, _):
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            // Standardized NSURL avoids file:///.file/id=... rejection by Chrome and WeChat.
            return url.standardizedFileURL as NSURL
        case .webURL(let url, _):
            return WebURLPasteboardWriter(url: url)
        case .plainText(let text):
            // Chat/Electron/Web inputs (WeChat, Chrome, etc.) treat NSFilePromiseProvider as a file
            // attachment and ignore `.string`. Default to pure NSString (works in all text inputs
            // and creates a `.textClipping` in Finder), and use Option-drag for `.txt` file promise.
            if preferTextFilePromise {
                return PlainTextPromiseProvider(text: text, delegate: textPromiseDelegate)
            }
            return text as NSString
        }
    }

    private func renderDragPreview(for item: ShelfItem, size: NSSize, badgeCount: Int?) -> NSImage {
        let baseIcon = store.thumbnail(for: item)
        let image = NSImage(size: size)
        image.lockFocus()

        let cardRect = NSRect(origin: .zero, size: size).insetBy(dx: 3, dy: 3)
        let bgPath = NSBezierPath(roundedRect: cardRect, xRadius: 12, yRadius: 12)
        NSColor(calibratedWhite: 0.16, alpha: 0.92).setFill()
        bgPath.fill()
        NSColor.white.withAlphaComponent(0.25).setStroke()
        bgPath.lineWidth = 1
        bgPath.stroke()

        let iconRect = cardRect.insetBy(dx: 8, dy: 8)
        baseIcon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)

        if let badgeCount {
            let text = "\(badgeCount)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            let textSize = text.size(withAttributes: attrs)
            let pillWidth = max(20, textSize.width + 10)
            let pillRect = NSRect(
                x: size.width - pillWidth - 1,
                y: size.height - 20,
                width: pillWidth,
                height: 19
            )
            let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 9.5, yRadius: 9.5)
            NSColor.controlAccentColor.setFill()
            pillPath.fill()

            let textOrigin = NSPoint(
                x: pillRect.midX - textSize.width / 2,
                y: pillRect.midY - textSize.height / 2
            )
            text.draw(at: textOrigin, withAttributes: attrs)
        }

        image.unlockFocus()
        return image
    }
}

private final class PlainTextPromiseDelegate: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "Snippet-\(formatter.string(from: Date())).txt"
    }

    func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        guard let provider = filePromiseProvider as? PlainTextPromiseProvider else {
            completionHandler(nil)
            return
        }
        do {
            try provider.textContent.write(to: url, atomically: true, encoding: .utf8)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }
}
