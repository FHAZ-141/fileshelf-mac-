import AppKit
import CoreGraphics
import SwiftUI

enum AnnotationTool: String, CaseIterable, Identifiable {
    case rectangle
    case arrow
    case brush
    case mosaic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rectangle: return "矩形"
        case .arrow: return "箭头"
        case .brush: return "画笔"
        case .mosaic: return "马赛克"
        }
    }

    var systemImage: String {
        switch self {
        case .rectangle: return "rectangle"
        case .arrow: return "arrow.up.right"
        case .brush: return "scribble.variable"
        case .mosaic: return "checkerboard.rectangle"
        }
    }
}

enum AnnotationColor: String, CaseIterable, Identifiable {
    case red
    case yellow
    case blue
    case green

    var id: String { rawValue }

    var nsColor: NSColor {
        switch self {
        case .red: return NSColor(calibratedRed: 0.96, green: 0.24, blue: 0.24, alpha: 1.0)
        case .yellow: return NSColor(calibratedRed: 0.98, green: 0.78, blue: 0.14, alpha: 1.0)
        case .blue: return NSColor(calibratedRed: 0.18, green: 0.56, blue: 0.98, alpha: 1.0)
        case .green: return NSColor(calibratedRed: 0.20, green: 0.78, blue: 0.35, alpha: 1.0)
        }
    }

    var swiftUIColor: Color { Color(nsColor: nsColor) }
}

struct AnnotationStroke {
    let tool: AnnotationTool
    let color: NSColor
    let lineWidth: CGFloat
    var points: [CGPoint] // Normalized 0...1 coordinates relative to image bounds
}

@MainActor
final class ImageAnnotatorController: NSObject, NSWindowDelegate {
    private var activeWindow: NSWindow?

    func openAnnotator(
        for imageURL: URL,
        onComplete: @escaping (URL, String) -> Void
    ) {
        guard let nsImage = NSImage(contentsOf: imageURL),
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return
        }

        activeWindow?.close()

        let state = AnnotatorState(image: nsImage, cgImage: cgImage, sourceURL: imageURL)
        let view = ImageAnnotatorView(
            state: state,
            onCancel: { [weak self] in
                self?.activeWindow?.close()
            },
            onSave: { [weak self] in
                if let saved = state.exportAnnotatedPNG() {
                    onComplete(saved.url, saved.displayName)
                }
                self?.activeWindow?.close()
            }
        )

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let maxW = min(900, screenFrame.width * 0.78)
        let maxH = min(680, screenFrame.height * 0.78)
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let scale = min(maxW / max(1, imgW), (maxH - 64) / max(1, imgH), 1.0)
        let winW = max(500, (imgW * scale).rounded() + 32)
        let winH = max(360, (imgH * scale).rounded() + 88)

        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = "图片标注 — \(imageURL.lastPathComponent)"
        window.styleMask = [.titled, .closable, .resizable]
        window.setContentSize(NSSize(width: winW, height: winH))
        window.center()
        window.delegate = self
        self.activeWindow = window

        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if let win = notification.object as? NSWindow, win === activeWindow {
            activeWindow = nil
        }
    }
}

@MainActor
private final class AnnotatorState: ObservableObject {
    let image: NSImage
    let cgImage: CGImage
    let sourceURL: URL

    @Published var selectedTool: AnnotationTool = .rectangle
    @Published var selectedColor: AnnotationColor = .red
    @Published var strokes: [AnnotationStroke] = []
    @Published var activeStroke: AnnotationStroke?

    init(image: NSImage, cgImage: CGImage, sourceURL: URL) {
        self.image = image
        self.cgImage = cgImage
        self.sourceURL = sourceURL
    }

    func undo() {
        if !strokes.isEmpty {
            strokes.removeLast()
        }
    }

    func clearAll() {
        strokes.removeAll()
        activeStroke = nil
    }

    func exportAnnotatedPNG() -> (url: URL, displayName: String)? {
        guard let cacheDir = try? ShelfStore.ensureCacheDirectory() else { return nil }
        let width = cgImage.width
        let height = cgImage.height

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.draw(cgImage, in: fullRect)

        for stroke in strokes {
            Self.draw(stroke: stroke, in: ctx, canvasSize: fullRect.size, baseImage: cgImage)
        }

        guard let finalImage = ctx.makeImage() else { return nil }
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let shortID = String(UUID().uuidString.prefix(4)).lowercased()
        let destURL = cacheDir.appendingPathComponent("\(stem)-annotated-\(shortID).png")
        let rep = NSBitmapImageRep(cgImage: finalImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else { return nil }

        do {
            try pngData.write(to: destURL, options: .atomic)
            return (destURL, "\(stem)-已标注.png")
        } catch {
            return nil
        }
    }

    static func draw(
        stroke: AnnotationStroke,
        in ctx: CGContext,
        canvasSize: CGSize,
        baseImage: CGImage
    ) {
        guard let firstNorm = stroke.points.first else { return }
        let scaleFactor = max(1.0, min(canvasSize.width, canvasSize.height) / 500.0)
        let width = stroke.lineWidth * scaleFactor

        func denorm(_ p: CGPoint) -> CGPoint {
            // Normalized points use AppKit bottom-left Y (0...1), matching CGContext.
            CGPoint(x: p.x * canvasSize.width, y: p.y * canvasSize.height)
        }

        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch stroke.tool {
        case .rectangle:
            guard let lastNorm = stroke.points.last else { return }
            let p1 = denorm(firstNorm)
            let p2 = denorm(lastNorm)
            let rect = CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: abs(p2.x - p1.x),
                height: abs(p2.y - p1.y)
            )
            guard rect.width > 1, rect.height > 1 else { return }
            ctx.setStrokeColor(stroke.color.cgColor)
            ctx.setLineWidth(width)
            let path = CGPath(roundedRect: rect, cornerWidth: 4 * scaleFactor, cornerHeight: 4 * scaleFactor, transform: nil)
            ctx.addPath(path)
            ctx.strokePath()

        case .arrow:
            guard let lastNorm = stroke.points.last else { return }
            let start = denorm(firstNorm)
            let end = denorm(lastNorm)
            let dx = end.x - start.x
            let dy = end.y - start.y
            let length = hypot(dx, dy)
            guard length > 4 else { return }

            let angle = atan2(dy, dx)
            let headLength = max(14 * scaleFactor, width * 4.2)
            let headAngle: CGFloat = .pi / 6.5

            let shaftEnd = CGPoint(
                x: end.x - cos(angle) * (headLength * 0.65),
                y: end.y - sin(angle) * (headLength * 0.65)
            )

            ctx.setStrokeColor(stroke.color.cgColor)
            ctx.setLineWidth(width)
            ctx.setLineCap(.round)
            ctx.move(to: start)
            ctx.addLine(to: shaftEnd)
            ctx.strokePath()

            let left = CGPoint(
                x: end.x - headLength * cos(angle - headAngle),
                y: end.y - headLength * sin(angle - headAngle)
            )
            let right = CGPoint(
                x: end.x - headLength * cos(angle + headAngle),
                y: end.y - headLength * sin(angle + headAngle)
            )
            ctx.setFillColor(stroke.color.cgColor)
            ctx.move(to: end)
            ctx.addLine(to: left)
            ctx.addLine(to: right)
            ctx.closePath()
            ctx.fillPath()

        case .brush:
            guard stroke.points.count >= 2 else { return }
            ctx.setStrokeColor(stroke.color.cgColor)
            ctx.setLineWidth(width)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.move(to: denorm(firstNorm))
            for pt in stroke.points.dropFirst() {
                ctx.addLine(to: denorm(pt))
            }
            ctx.strokePath()

        case .mosaic:
            guard let lastNorm = stroke.points.last else { return }
            let p1 = denorm(firstNorm)
            let p2 = denorm(lastNorm)
            let rect = CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: abs(p2.x - p1.x),
                height: abs(p2.y - p1.y)
            ).intersection(CGRect(origin: .zero, size: canvasSize))
            guard rect.width >= 4, rect.height >= 4 else { return }

            // Crop corresponding region from base CGImage (CGImage.cropping uses top-left origin).
            let imgW = CGFloat(baseImage.width)
            let imgH = CGFloat(baseImage.height)
            let cropRect = CGRect(
                x: (rect.minX / canvasSize.width) * imgW,
                y: ((canvasSize.height - rect.maxY) / canvasSize.height) * imgH,
                width: (rect.width / canvasSize.width) * imgW,
                height: (rect.height / canvasSize.height) * imgH
            ).integral

            guard let cropped = baseImage.cropping(to: cropRect) else { return }
            let blockSize = max(8, Int(min(imgW, imgH) / 55))
            let tinyW = max(1, Int(cropRect.width) / blockSize)
            let tinyH = max(1, Int(cropRect.height) / blockSize)

            guard let tinyCtx = CGContext(
                data: nil,
                width: tinyW,
                height: tinyH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            tinyCtx.interpolationQuality = .low
            tinyCtx.draw(cropped, in: CGRect(x: 0, y: 0, width: tinyW, height: tinyH))
            guard let tinyImage = tinyCtx.makeImage() else { return }

            ctx.interpolationQuality = .none
            ctx.draw(tinyImage, in: rect)
        }
    }
}

private struct ImageAnnotatorView: View {
    @ObservedObject var state: AnnotatorState
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
                .opacity(0.25)
            AnnotationCanvasRepresentable(state: state)
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .underPageBackgroundColor))
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(AnnotationTool.allCases) { tool in
                    let selected = (state.selectedTool == tool)
                    Button {
                        state.selectedTool = tool
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: tool.systemImage)
                                .font(.system(size: 12, weight: .semibold))
                            Text(tool.title)
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(selected ? .white : .primary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .fill(selected ? Color.accentColor : Color.primary.opacity(0.07))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()
                .frame(height: 20)

            HStack(spacing: 6) {
                ForEach(AnnotationColor.allCases) { color in
                    Button {
                        state.selectedColor = color
                    } label: {
                        Circle()
                            .fill(color.swiftUIColor)
                            .frame(width: 16, height: 16)
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        Color.primary,
                                        lineWidth: state.selectedColor == color ? 2 : 0
                                    )
                                    .padding(-2)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            Button {
                state.undo()
            } label: {
                Label("撤销", systemImage: "arrow.uturn.backward")
                    .font(.system(size: 11.5))
            }
            .disabled(state.strokes.isEmpty)
            .keyboardShortcut("z", modifiers: .command)

            Button("取消", action: onCancel)
                .keyboardShortcut(.cancelAction)

            Button("完成入架", action: onSave)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct AnnotationCanvasRepresentable: NSViewRepresentable {
    @ObservedObject var state: AnnotatorState

    func makeNSView(context: Context) -> AnnotationCanvasView {
        AnnotationCanvasView(state: state)
    }

    func updateNSView(_ nsView: AnnotationCanvasView, context: Context) {
        nsView.needsDisplay = true
    }
}

@MainActor
private final class AnnotationCanvasView: NSView {
    private let state: AnnotatorState

    init(state: AnnotatorState) {
        self.state = state
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func imageDisplayRect() -> CGRect {
        let imgW = CGFloat(state.cgImage.width)
        let imgH = CGFloat(state.cgImage.height)
        guard imgW > 0, imgH > 0, bounds.width > 0, bounds.height > 0 else { return .zero }

        let scale = min(bounds.width / imgW, bounds.height / imgH)
        let drawW = imgW * scale
        let drawH = imgH * scale
        return CGRect(
            x: (bounds.width - drawW) / 2,
            y: (bounds.height - drawH) / 2,
            width: drawW,
            height: drawH
        )
    }

    private func normalizedPoint(from windowPoint: NSPoint) -> CGPoint? {
        let local = convert(windowPoint, from: nil)
        let imgRect = imageDisplayRect()
        guard imgRect.width > 0, imgRect.height > 0 else { return nil }
        let nx = min(max((local.x - imgRect.minX) / imgRect.width, 0), 1)
        let ny = min(max((local.y - imgRect.minY) / imgRect.height, 0), 1)
        return CGPoint(x: nx, y: ny)
    }

    override func mouseDown(with event: NSEvent) {
        guard let norm = normalizedPoint(from: event.locationInWindow) else { return }
        state.activeStroke = AnnotationStroke(
            tool: state.selectedTool,
            color: state.selectedColor.nsColor,
            lineWidth: state.selectedTool == .brush ? 3.5 : 3.0,
            points: [norm]
        )
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard var stroke = state.activeStroke,
              let norm = normalizedPoint(from: event.locationInWindow) else { return }

        if stroke.tool == .brush {
            stroke.points.append(norm)
        } else {
            if stroke.points.count >= 2 {
                stroke.points[1] = norm
            } else {
                stroke.points.append(norm)
            }
        }
        state.activeStroke = stroke
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let stroke = state.activeStroke else { return }
        state.activeStroke = nil
        if stroke.points.count >= 2 {
            state.strokes.append(stroke)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let imgRect = imageDisplayRect()
        guard imgRect.width > 0, imgRect.height > 0 else { return }

        ctx.saveGState()
        ctx.translateBy(x: imgRect.minX, y: imgRect.minY)
        let localBounds = CGRect(origin: .zero, size: imgRect.size)
        ctx.draw(state.cgImage, in: localBounds)

        for stroke in state.strokes {
            AnnotatorState.draw(stroke: stroke, in: ctx, canvasSize: imgRect.size, baseImage: state.cgImage)
        }
        if let active = state.activeStroke {
            AnnotatorState.draw(stroke: active, in: ctx, canvasSize: imgRect.size, baseImage: state.cgImage)
        }
        ctx.restoreGState()

        NSColor.separatorColor.setStroke()
        NSBezierPath(rect: imgRect).stroke()
    }
}
