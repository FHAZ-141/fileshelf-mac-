import AppKit
import Foundation

/// Snipaste-style floating image pin manager.
@MainActor
final class FloatingImageManager {
    private var panels: [UUID: FloatingImagePanel] = [:]
    var onOCRRequested: ((URL, NSImage) -> Void)?

    func pinImage(at url: URL) {
        guard let image = NSImage(contentsOf: url) else { return }
        let id = UUID()
        let panel = FloatingImagePanel(
            id: id,
            image: image,
            sourceURL: url,
            onOCR: { [weak self] targetURL, targetImage in
                self?.onOCRRequested?(targetURL, targetImage)
            },
            onClose: { [weak self] closedID in
                self?.panels.removeValue(forKey: closedID)
            }
        )
        panels[id] = panel
        panel.showCenteredNearCursor()
    }

    func closeAll() {
        for panel in panels.values {
            panel.orderOut(nil)
        }
        panels.removeAll()
    }
}

@MainActor
private final class FloatingImagePanel: NSPanel {
    let pinID: UUID
    private let baseSize: NSSize
    private var currentScale: CGFloat = 1.0
    private let imageView: FloatingImageContentView
    private let onClose: (UUID) -> Void

    init(
        id: UUID,
        image: NSImage,
        sourceURL: URL,
        onOCR: @escaping (URL, NSImage) -> Void,
        onClose: @escaping (UUID) -> Void
    ) {
        self.pinID = id
        self.onClose = onClose

        // Fit comfortably inside 480x480 initial bounds while preserving aspect ratio.
        let rawSize = image.size
        let maxDim: CGFloat = 440
        let fitRatio = min(1.0, maxDim / max(1, max(rawSize.width, rawSize.height)))
        let initialSize = NSSize(
            width: max(80, (rawSize.width * fitRatio).rounded()),
            height: max(80, (rawSize.height * fitRatio).rounded())
        )
        self.baseSize = initialSize

        let rect = NSRect(origin: .zero, size: initialSize)
        self.imageView = FloatingImageContentView(frame: rect, image: image, sourceURL: sourceURL)

        super.init(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        becomesKeyOnlyIfNeeded = true

        imageView.onZoomDelta = { [weak self] factor in
            self?.applyZoom(factor: factor)
        }
        imageView.onOpacityDelta = { [weak self] delta in
            self?.adjustOpacity(delta: delta)
        }
        imageView.onSetOpacity = { [weak self] alpha in
            self?.alphaValue = alpha
        }
        imageView.onReset = { [weak self] in
            self?.resetTransform()
        }
        imageView.onOCR = {
            onOCR(sourceURL, image)
        }
        imageView.onClose = { [weak self] in
            self?.closePin()
        }

        contentView = imageView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        closePin()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 { // Esc
            closePin()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            closePin()
            return
        }
        super.keyDown(with: event)
    }

    func showCenteredNearCursor() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        var origin = NSPoint(
            x: mouse.x - frame.width / 2,
            y: mouse.y - frame.height / 2
        )
        if let vf = screen?.visibleFrame {
            origin.x = min(max(origin.x, vf.minX + 12), max(vf.minX + 12, vf.maxX - frame.width - 12))
            origin.y = min(max(origin.y, vf.minY + 12), max(vf.minY + 12, vf.maxY - frame.height - 12))
        }
        setFrameOrigin(origin)
        orderFrontRegardless()
    }

    private func applyZoom(factor: CGFloat) {
        let newScale = min(max(currentScale * factor, 0.25), 3.0)
        guard abs(newScale - currentScale) > 0.001 else { return }
        currentScale = newScale

        let newSize = NSSize(
            width: max(60, (baseSize.width * currentScale).rounded()),
            height: max(60, (baseSize.height * currentScale).rounded())
        )
        let center = NSPoint(x: frame.midX, y: frame.midY)
        let newFrame = NSRect(
            x: center.x - newSize.width / 2,
            y: center.y - newSize.height / 2,
            width: newSize.width,
            height: newSize.height
        )
        setFrame(newFrame, display: true)
    }

    private func adjustOpacity(delta: CGFloat) {
        alphaValue = min(max(alphaValue + delta, 0.25), 1.0)
    }

    private func resetTransform() {
        currentScale = 1.0
        alphaValue = 1.0
        let center = NSPoint(x: frame.midX, y: frame.midY)
        let newFrame = NSRect(
            x: center.x - baseSize.width / 2,
            y: center.y - baseSize.height / 2,
            width: baseSize.width,
            height: baseSize.height
        )
        setFrame(newFrame, display: true)
    }

    private func closePin() {
        orderOut(nil)
        onClose(pinID)
    }
}

@MainActor
private final class FloatingImageContentView: NSView {
    private let image: NSImage
    private let sourceURL: URL
    private let imgView: NSImageView
    private let closeButton: NSButton
    private var trackingAreaRef: NSTrackingArea?

    var onZoomDelta: ((CGFloat) -> Void)?
    var onOpacityDelta: ((CGFloat) -> Void)?
    var onSetOpacity: ((CGFloat) -> Void)?
    var onReset: (() -> Void)?
    var onOCR: (() -> Void)?
    var onClose: (() -> Void)?

    init(frame: NSRect, image: NSImage, sourceURL: URL) {
        self.image = image
        self.sourceURL = sourceURL
        self.imgView = NSImageView(frame: frame)
        self.closeButton = NSButton(frame: .zero)
        super.init(frame: frame)

        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 1.5
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.65).cgColor

        imgView.image = image
        imgView.imageScaling = .scaleAxesIndependently
        imgView.autoresizingMask = [.width, .height]
        addSubview(imgView)

        closeButton.bezelStyle = .circular
        closeButton.isBordered = false
        closeButton.wantsLayer = true
        closeButton.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        closeButton.layer?.cornerRadius = 11
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "关闭贴图")
        closeButton.contentTintColor = .white
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.alphaValue = 0.0
        addSubview(closeButton)

        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            closeButton.widthAnchor.constraint(equalToConstant: 22),
            closeButton.heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            closeButton.animator().alphaValue = 1.0
        }
    }

    override func mouseExited(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            closeButton.animator().alphaValue = 0.0
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onClose?()
            return
        }
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.1 else { return }
        if event.modifierFlags.contains(.option) {
            onOpacityDelta?(delta > 0 ? 0.05 : -0.05)
        } else {
            let factor: CGFloat = delta > 0 ? 1.05 : 0.95
            onZoomDelta?(factor)
        }
    }

    override func magnify(with event: NSEvent) {
        let factor = 1.0 + event.magnification
        onZoomDelta?(factor)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()

        let copyItem = NSMenuItem(title: "复制图片", action: #selector(copyImageAction), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)

        let ocrItem = NSMenuItem(title: "OCR 识别文字", action: #selector(ocrAction), keyEquivalent: "")
        ocrItem.target = self
        menu.addItem(ocrItem)

        menu.addItem(.separator())

        let opacityMenu = NSMenu()
        for pct in [100, 80, 60, 40] {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(setOpacityAction(_:)), keyEquivalent: "")
            item.tag = pct
            item.target = self
            opacityMenu.addItem(item)
        }
        let opacityParent = NSMenuItem(title: "透明度（⌥ + 滚轮）", action: nil, keyEquivalent: "")
        opacityParent.submenu = opacityMenu
        menu.addItem(opacityParent)

        let resetItem = NSMenuItem(title: "重置大小与透明度", action: #selector(resetAction), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)

        menu.addItem(.separator())

        let closeItem = NSMenuItem(title: "关闭贴图 (双击 / Esc)", action: #selector(closeClicked), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)

        return menu
    }

    @objc private func copyImageAction() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([image])
    }

    @objc private func ocrAction() {
        onOCR?()
    }

    @objc private func setOpacityAction(_ sender: NSMenuItem) {
        onSetOpacity?(CGFloat(sender.tag) / 100.0)
    }

    @objc private func resetAction() {
        onReset?()
    }

    @objc private func closeClicked() {
        onClose?()
    }
}
