import AppKit
import Foundation
import ImageIO
import PDFKit
import QuickLookUI
import UniformTypeIdentifiers
import Vision

enum ImageActionKind: Sendable {
    case convertToJPEG
    case convertToPNG
    case resizeHalf
}

@MainActor
final class ShelfQuickLookController: NSObject, @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private var previewURLs: [URL] = []

    func preview(items: [ShelfItem], from hostWindow: NSWindow?) {
        let urls = items.compactMap { item -> URL? in
            guard !item.isMissing, let url = item.fileURL,
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            return url
        }
        guard !urls.isEmpty else { return }

        previewURLs = urls
        guard let panel = QLPreviewPanel.shared() else { return }

        NSApplication.shared.activate(ignoringOtherApps: true)
        // Ensure the host ShelfPanel is in the active responder chain so macOS calls
        // beginPreviewPanelControl, AND assign dataSource/delegate directly as safeguard.
        hostWindow?.makeKeyAndOrderFront(nil)
        panel.dataSource = self
        panel.delegate = self
        panel.currentPreviewItemIndex = 0
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewURLs.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        previewURLs[index] as NSURL
    }
}

@MainActor
enum FileActions {
    static func isImageItem(_ item: ShelfItem) -> Bool {
        guard !item.isMissing, let url = item.fileURL else { return false }
        let ext = url.pathExtension.lowercased()
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .image)
    }

    static func shareViaAirDrop(items: [ShelfItem]) {
        let urls = validFileURLs(from: items)
        guard !urls.isEmpty else { return }
        guard let service = NSSharingService(named: .sendViaAirDrop) else { return }
        service.perform(withItems: urls)
    }

    static func copyToClipboard(items: [ShelfItem]) {
        let pb = NSPasteboard.general
        pb.clearContents()

        let fileURLs = validFileURLs(from: items)
        if !fileURLs.isEmpty {
            pb.writeObjects(fileURLs.map { $0.standardizedFileURL as NSURL })
            return
        }

        let strings = items.compactMap { item -> String? in
            switch item.kind {
            case .webURL(let url, _): return url.absoluteString
            case .plainText(let text): return text
            default: return nil
            }
        }
        if !strings.isEmpty {
            pb.setString(strings.joined(separator: "\n"), forType: .string)
        }
    }

    static func copyPaths(items: [ShelfItem]) {
        let paths = validFileURLs(from: items).map(\.path)
        guard !paths.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(paths.joined(separator: "\n"), forType: .string)
    }

    static func revealInFinder(items: [ShelfItem]) {
        let urls = validFileURLs(from: items)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    static func createZipArchive(items: [ShelfItem], store: ShelfStore) {
        let urls = validFileURLs(from: items)
        guard !urls.isEmpty, let cacheDir = try? ShelfStore.ensureCacheDirectory() else { return }

        let baseName: String
        if urls.count == 1 {
            baseName = urls[0].deletingPathExtension().lastPathComponent
        } else {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            baseName = "Archive-\(formatter.string(from: Date()))"
        }

        let shortID = String(UUID().uuidString.prefix(4)).lowercased()
        let zipFileName = "\(baseName)-\(shortID).zip"
        let destURL = cacheDir.appendingPathComponent(zipFileName)

        DispatchQueue.global(qos: .userInitiated).async {
            let success: Bool
            if urls.count == 1 {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                proc.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", urls[0].path, destURL.path]
                success = (try? proc.run()) != nil && { proc.waitUntilExit(); return proc.terminationStatus == 0 }()
            } else {
                // Stage symlinks in a temp directory so `ditto` preserves folder hierarchy
                // with zero file copying and automatically disambiguates duplicate basenames.
                let stageDir = cacheDir.appendingPathComponent("zip-stage-\(shortID)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: stageDir) }
                do {
                    try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
                    var usedNames: Set<String> = []
                    for url in urls {
                        let base = url.deletingPathExtension().lastPathComponent
                        let ext = url.pathExtension
                        var candidate = url.lastPathComponent
                        var suffix = 2
                        while usedNames.contains(candidate.lowercased()) {
                            candidate = ext.isEmpty ? "\(base)-\(suffix)" : "\(base)-\(suffix).\(ext)"
                            suffix += 1
                        }
                        usedNames.insert(candidate.lowercased())
                        let linkURL = stageDir.appendingPathComponent(candidate)
                        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: url)
                    }
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                    proc.arguments = ["-c", "-k", "--sequesterRsrc", stageDir.path, destURL.path]
                    success = (try? proc.run()) != nil && { proc.waitUntilExit(); return proc.terminationStatus == 0 }()
                } catch {
                    success = false
                }
            }

            if success && FileManager.default.fileExists(atPath: destURL.path) {
                Task { @MainActor in
                    store.addCachedFile(at: destURL, suggestedName: "\(baseName).zip")
                }
            }
        }
    }

    static func processImages(items: [ShelfItem], action: ImageActionKind, store: ShelfStore) {
        let imageURLs = items.compactMap { isImageItem($0) ? $0.fileURL : nil }
        guard !imageURLs.isEmpty, let cacheDir = try? ShelfStore.ensureCacheDirectory() else { return }

        DispatchQueue.global(qos: .userInitiated).async {
            var outputs: [(URL, String)] = []

            for url in imageURLs {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { continue }
                let stem = url.deletingPathExtension().lastPathComponent
                let shortID = String(UUID().uuidString.prefix(4)).lowercased()

                let outputCGImage: CGImage?
                let targetUTType: UTType
                let targetExt: String
                let displayName: String
                var properties: [CFString: Any] = [:]

                switch action {
                case .convertToJPEG:
                    outputCGImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
                    targetUTType = .jpeg
                    targetExt = "jpg"
                    displayName = "\(stem).jpg"
                    properties[kCGImageDestinationLossyCompressionQuality] = 0.82

                case .convertToPNG:
                    outputCGImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
                    targetUTType = .png
                    targetExt = "png"
                    displayName = "\(stem).png"

                case .resizeHalf:
                    let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                    let w = (props?[kCGImagePropertyPixelWidth] as? CGFloat) ?? 0
                    let h = (props?[kCGImagePropertyPixelHeight] as? CGFloat) ?? 0
                    let maxDim = max(1, Int((max(w, h) * 0.5).rounded()))
                    let thumbOpts: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: maxDim
                    ]
                    outputCGImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary)
                    targetUTType = .jpeg
                    targetExt = "jpg"
                    displayName = "\(stem)-50%.jpg"
                    properties[kCGImageDestinationLossyCompressionQuality] = 0.85
                }

                guard let finalImage = outputCGImage else { continue }
                let destURL = cacheDir.appendingPathComponent("\(stem)-\(shortID).\(targetExt)")
                guard let dest = CGImageDestinationCreateWithURL(
                    destURL as CFURL,
                    targetUTType.identifier as CFString,
                    1,
                    nil
                ) else { continue }

                CGImageDestinationAddImage(dest, finalImage, properties as CFDictionary)
                if CGImageDestinationFinalize(dest) {
                    outputs.append((destURL, displayName))
                }
            }

            guard !outputs.isEmpty else { return }
            Task { @MainActor in
                let batchID = outputs.count > 1 ? UUID() : nil
                for (url, name) in outputs {
                    store.addCachedFile(at: url, suggestedName: name, intoBatchGroupID: batchID)
                }
            }
        }
    }

    static func recognizeText(from items: [ShelfItem], store: ShelfStore) {
        let imageURLs = items.compactMap { isImageItem($0) ? $0.fileURL : nil }
        guard !imageURLs.isEmpty else { return }
        recognizeText(fromURLs: imageURLs, store: store)
    }

    static func recognizeText(fromURLs urls: [URL], store: ShelfStore) {
        guard !urls.isEmpty else { return }

        DispatchQueue.global(qos: .userInitiated).async {
            var allChunks: [String] = []

            for url in urls {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
                request.usesLanguageCorrection = true

                let handler = VNImageRequestHandler(url: url, options: [:])
                do {
                    try handler.perform([request])
                    let lines = (request.results ?? []).compactMap { observation in
                        observation.topCandidates(1).first?.string
                    }
                    if !lines.isEmpty {
                        allChunks.append(lines.joined(separator: "\n"))
                    }
                } catch {}
            }

            let combined = allChunks.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !combined.isEmpty else { return }

            Task { @MainActor in
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(combined, forType: .string)
                store.addPlainText(combined)
            }
        }
    }

    static func recognizeText(fromCGImage cgImage: CGImage, store: ShelfStore) {
        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            request.usesLanguageCorrection = true

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
                let lines = (request.results ?? []).compactMap { observation in
                    observation.topCandidates(1).first?.string
                }
                let combined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !combined.isEmpty else { return }

                Task { @MainActor in
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(combined, forType: .string)
                    store.addPlainText(combined)
                }
            } catch {}
        }
    }

    static func stripEXIF(items: [ShelfItem], store: ShelfStore) {
        let imageURLs = items.compactMap { isImageItem($0) ? $0.fileURL : nil }
        guard !imageURLs.isEmpty, let cacheDir = try? ShelfStore.ensureCacheDirectory() else { return }

        DispatchQueue.global(qos: .userInitiated).async {
            var outputs: [(URL, String)] = []

            for url in imageURLs {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                    continue
                }
                let ext = url.pathExtension.lowercased()
                let isPNG = (ext == "png")
                let targetType: UTType = isPNG ? .png : .jpeg
                let targetExt = isPNG ? "png" : "jpg"
                let stem = url.deletingPathExtension().lastPathComponent
                let shortID = String(UUID().uuidString.prefix(4)).lowercased()
                let destURL = cacheDir.appendingPathComponent("\(stem)-clean-\(shortID).\(targetExt)")

                guard let dest = CGImageDestinationCreateWithURL(
                    destURL as CFURL,
                    targetType.identifier as CFString,
                    1,
                    nil
                ) else { continue }

                var props: [CFString: Any] = [:]
                if !isPNG {
                    props[kCGImageDestinationLossyCompressionQuality] = 0.92
                }
                // Writing raw CGImage without source metadata strips 100% of EXIF/GPS/TIFF/IPTC tags.
                CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
                if CGImageDestinationFinalize(dest) {
                    outputs.append((destURL, "\(stem)-无EXIF.\(targetExt)"))
                }
            }

            guard !outputs.isEmpty else { return }
            Task { @MainActor in
                let batchID = outputs.count > 1 ? UUID() : nil
                for (url, name) in outputs {
                    store.addCachedFile(at: url, suggestedName: name, intoBatchGroupID: batchID)
                }
            }
        }
    }

    static func mergeImagesToPDF(items: [ShelfItem], store: ShelfStore) {
        let imageURLs = items.compactMap { isImageItem($0) ? $0.fileURL : nil }
        guard imageURLs.count >= 2, let cacheDir = try? ShelfStore.ensureCacheDirectory() else { return }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let shortID = String(UUID().uuidString.prefix(4)).lowercased()
        let displayName = "Merged-\(formatter.string(from: Date())).pdf"
        let destURL = cacheDir.appendingPathComponent("Merged-\(formatter.string(from: Date()))-\(shortID).pdf")

        DispatchQueue.global(qos: .userInitiated).async {
            let doc = PDFDocument()
            var pageIndex = 0
            for url in imageURLs {
                guard let image = NSImage(contentsOf: url),
                      let page = PDFPage(image: image) else { continue }
                doc.insert(page, at: pageIndex)
                pageIndex += 1
            }

            guard pageIndex > 0, doc.write(to: destURL) else { return }
            Task { @MainActor in
                store.addCachedFile(at: destURL, suggestedName: displayName)
            }
        }
    }

    static func stitchImagesVertically(items: [ShelfItem], store: ShelfStore) {
        let imageURLs = items.compactMap { isImageItem($0) ? $0.fileURL : nil }
        guard imageURLs.count >= 2, let cacheDir = try? ShelfStore.ensureCacheDirectory() else { return }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let shortID = String(UUID().uuidString.prefix(4)).lowercased()
        let displayName = "Stitched-\(formatter.string(from: Date())).png"
        let destURL = cacheDir.appendingPathComponent("Stitched-\(formatter.string(from: Date()))-\(shortID).png")

        DispatchQueue.global(qos: .userInitiated).async {
            var cgImages: [CGImage] = []
            for url in imageURLs {
                if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                   let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                    cgImages.append(img)
                }
            }
            guard cgImages.count >= 2 else { return }

            let maxW = cgImages.map(\.width).max() ?? 1080
            let targetWidth = min(maxW, 2400)
            let scaledHeights = cgImages.map { img -> Int in
                let ratio = CGFloat(targetWidth) / CGFloat(max(1, img.width))
                return max(1, Int((CGFloat(img.height) * ratio).rounded()))
            }
            let totalHeight = scaledHeights.reduce(0, +)
            guard totalHeight > 0 else { return }

            guard let ctx = CGContext(
                data: nil,
                width: targetWidth,
                height: totalHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }

            ctx.interpolationQuality = .high
            var cursorY = totalHeight
            for (img, h) in zip(cgImages, scaledHeights) {
                cursorY -= h
                ctx.draw(img, in: CGRect(x: 0, y: cursorY, width: targetWidth, height: h))
            }

            guard let stitched = ctx.makeImage(),
                  let dest = CGImageDestinationCreateWithURL(
                      destURL as CFURL,
                      UTType.png.identifier as CFString,
                      1,
                      nil
                  ) else { return }

            CGImageDestinationAddImage(dest, stitched, nil)
            guard CGImageDestinationFinalize(dest) else { return }

            Task { @MainActor in
                store.addCachedFile(at: destURL, suggestedName: displayName)
            }
        }
    }

    static func promptRename(item: ShelfItem, store: ShelfStore) {
        guard !item.isMissing, let url = item.fileURL else { return }

        NSApplication.shared.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "重命名文件"
        if case .localFile = item.kind {
            alert.informativeText = "将直接重命名本地文件，并同步更新暂存架引用。"
        } else {
            alert.informativeText = "修改此临时文件的名称，拖出后将使用新文件名。"
        }

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = item.displayName
        alert.accessoryView = field
        alert.addButton(withTitle: "重命名")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field

        if alert.runModal() == .alertFirstButtonReturn {
            let trimmed = field.stringValue
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "/", with: "-")
            guard !trimmed.isEmpty, trimmed != item.displayName else { return }

            let ext = url.pathExtension
            let finalName: String
            if !ext.isEmpty && (trimmed as NSString).pathExtension.isEmpty {
                finalName = "\(trimmed).\(ext)"
            } else {
                finalName = trimmed
            }
            _ = store.renameItem(id: item.id, newFileName: finalName)
        }
    }

    static func runCustomAction(_ action: CustomAction, items: [ShelfItem], store: ShelfStore) {
        let urls = validFileURLs(from: items)
        guard !urls.isEmpty else { return }
        let paths = urls.map(\.path)
        let cmd = action.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return }

        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            let stdoutPipe = Pipe()
            proc.standardOutput = stdoutPipe
            proc.standardError = Pipe()

            switch action.kind {
            case .shellCommand:
                proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
                // Pass file paths as positional args ("$1", "$@") and also support {file}/{dir} placeholders.
                let firstQuoted = shellQuote(paths[0])
                let dirQuoted = shellQuote(urls[0].deletingLastPathComponent().path)
                let allQuoted = paths.map(shellQuote).joined(separator: " ")
                let expanded = cmd
                    .replacingOccurrences(of: "{files}", with: allQuoted)
                    .replacingOccurrences(of: "{file}", with: firstQuoted)
                    .replacingOccurrences(of: "{dir}", with: dirQuoted)
                // `zsh -c <script> <arg0> <arg1...>` sets `$1`, `$2`, `"$@"` to the selected file paths.
                proc.arguments = ["-c", expanded, "fileshelf-action"] + paths

            case .appleShortcut:
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                var args = ["run", cmd]
                for p in paths {
                    args.append(contentsOf: ["-i", p])
                }
                proc.arguments = args
            }

            do {
                try proc.run()
                let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0 else { return }

                let output = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !output.isEmpty else { return }

                switch action.outputMode {
                case .none:
                    break
                case .copyAndAddText:
                    Task { @MainActor in
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(output, forType: .string)
                        store.addPlainText(output)
                    }
                case .addOutputFiles:
                    let outURLs = output
                        .split(whereSeparator: \.isNewline)
                        .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { FileManager.default.fileExists(atPath: $0) }
                        .map { URL(fileURLWithPath: $0) }
                    if !outURLs.isEmpty {
                        Task { @MainActor in
                            store.addLocalFiles(outURLs)
                        }
                    }
                }
            } catch {}
        }
    }

    private nonisolated static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func validFileURLs(from items: [ShelfItem]) -> [URL] {
        items.compactMap { item -> URL? in
            guard !item.isMissing, let url = item.fileURL,
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            return url
        }
    }
}
