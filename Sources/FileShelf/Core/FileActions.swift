import AppKit
import Foundation
import ImageIO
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
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                proc.arguments = ["-r", "-j", "-q", destURL.path] + urls.map(\.path)
                success = (try? proc.run()) != nil && { proc.waitUntilExit(); return proc.terminationStatus == 0 }()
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

    private static func validFileURLs(from items: [ShelfItem]) -> [URL] {
        items.compactMap { item -> URL? in
            guard !item.isMissing, let url = item.fileURL,
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            return url
        }
    }
}
