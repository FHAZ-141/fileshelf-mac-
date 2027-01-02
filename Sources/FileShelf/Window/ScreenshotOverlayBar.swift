import AppKit
import CoreGraphics
import SwiftUI

enum ScreenshotCaptureTarget: Sendable {
    case frozenImage(CGImage)                   // Already cropped/captured from instant freeze-frame
    case rect(CGRect)                           // Live fallback: CoreGraphics top-left coordinates
    case window(CGWindowID, fallback: CGImage?) // Occlusion-penetrating window capture (desktopIndependentWindow)
    case fullscreen                             // Live fallback
    case delayed3s
}

/// Manages the Windows 11 / Snipaste–style `⇧⌘S` freeze-frame capture experience:
/// - Captures a frozen Retina snapshot of the screen the exact millisecond `⇧⌘S` is pressed
///   (BEFORE activating FileShelf, so Control Center, dropdown menus, and popovers stay frozen!).
/// - Displays the frozen frame inside a full-screen overlay + floating Liquid Glass top mode bar.
/// - Dragging a rect or clicking a window crops directly from the frozen CGImage in < 5ms.
@MainActor
final class ScreenshotSessionController {
    private var overlayWindows: [CaptureOverlayWindow] = []
    private var modeBarPanel: ScreenshotBarPanel?
    private var activeMode: ScreenshotMode = .area
    private var onModeChanged: ((ScreenshotMode) -> Void)?
    private var onCaptureTarget: ((ScreenshotMode, ScreenshotCaptureTarget) -> Void)?
    private var onCancel: (() -> Void)?

    var isActive: Bool { !overlayWindows.isEmpty }

    func beginSession(
        rememberedMode: ScreenshotMode,
        frozenSnapshots: [CGDirectDisplayID: CGImage],
        onModeChanged: @escaping (ScreenshotMode) -> Void,
        onCaptureTarget: @escaping (ScreenshotMode, ScreenshotCaptureTarget) -> Void,
        onCancel: @escaping () -> Void
    ) {
        endSession()
        self.activeMode = rememberedMode
        self.onModeChanged = onModeChanged
        self.onCaptureTarget = onCaptureTarget
        self.onCancel = onCancel

        let windowSnapshots = Self.fetchVisibleWindows()

        for screen in NSScreen.screens {
            let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            let frozen = frozenSnapshots[displayID]
            let overlay = CaptureOverlayWindow(
                screen: screen,
                frozenImage: frozen,
                mode: rememberedMode,
                windows: windowSnapshots,
                onComplete: { [weak self] target in
                    self?.completeCapture(target: target)
                },
                onCancel: { [weak self] in
                    self?.cancelSession()
                },
                onSelectModeShortcut: { [weak self] newMode in
                    self?.switchMode(to: newMode)
                }
            )
            overlayWindows.append(overlay)
            overlay.orderFrontRegardless()
        }

        let bar = ScreenshotBarPanel(
            initialMode: rememberedMode,
            onSelectMode: { [weak self] newMode in
                self?.switchMode(to: newMode)
            },
            onCancel: { [weak self] in
                self?.cancelSession()
            }
        )
        self.modeBarPanel = bar
        bar.showAtTopCenter(mode: rememberedMode)

        NSApplication.shared.activate(ignoringOtherApps: true)
        overlayWindows.first?.makeKeyAndOrderFront(nil)
        bar.orderFrontRegardless()
    }

    func endSession() {
        modeBarPanel?.orderOut(nil)
        modeBarPanel = nil
        for window in overlayWindows {
            window.orderOut(nil)
        }
        overlayWindows.removeAll()
        NSCursor.arrow.set()
    }

    private func switchMode(to newMode: ScreenshotMode) {
        activeMode = newMode
        onModeChanged?(newMode)
        modeBarPanel?.updateSelectedMode(newMode)
        for overlay in overlayWindows {
            overlay.updateMode(newMode)
        }

        if newMode == .fullscreen {
            // Use the already-frozen snapshot of the display where the mouse currently resides.
            let mouse = NSEvent.mouseLocation
            let activeOverlay = overlayWindows.first(where: { $0.frame.contains(mouse) })
                ?? overlayWindows.first
            if let frozen = activeOverlay?.frozenImage {
                completeCapture(target: .frozenImage(frozen))
            } else {
                completeCapture(target: .fullscreen)
            }
        } else if newMode == .delayed3s {
            completeCapture(target: .delayed3s)
        }
    }

    private func completeCapture(target: ScreenshotCaptureTarget) {
        let mode = activeMode
        let callback = onCaptureTarget
        endSession()
        callback?(mode, target)
    }

    private func cancelSession() {
        let callback = onCancel
        endSession()
        callback?()
    }

    private static func fetchVisibleWindows() -> [WindowSnapshot] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let infoList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        var results: [WindowSnapshot] = []

        for info in infoList {
            guard let windowID = info[kCGWindowNumber as String] as? CGWindowID,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID != ownPID,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  cgRect.width >= 40,
                  cgRect.height >= 40 else {
                continue
            }

            let nsRect = NSRect(
                x: cgRect.origin.x,
                y: primaryHeight - (cgRect.origin.y + cgRect.height),
                width: cgRect.width,
                height: cgRect.height
            )
            results.append(WindowSnapshot(id: windowID, appKitFrame: nsRect))
        }
        return results
    }
}

private struct WindowSnapshot {
    let id: CGWindowID
    let appKitFrame: NSRect
}

// MARK: - Full-Screen Direct Capture Overlay (with Freeze-Frame Support)

@MainActor
private final class CaptureOverlayWindow: NSPanel {
    let frozenImage: CGImage?
    private let overlayView: CaptureOverlayView
    private let onSelectModeShortcut: (ScreenshotMode) -> Void
    private let onCancel: () -> Void
    private let onComplete: (ScreenshotCaptureTarget) -> Void

    init(
        screen: NSScreen,
        frozenImage: CGImage?,
        mode: ScreenshotMode,
        windows: [WindowSnapshot],
        onComplete: @escaping (ScreenshotCaptureTarget) -> Void,
        onCancel: @escaping () -> Void,
        onSelectModeShortcut: @escaping (ScreenshotMode) -> Void
    ) {
        self.frozenImage = frozenImage
        self.onComplete = onComplete
        self.onCancel = onCancel
        self.onSelectModeShortcut = onSelectModeShortcut
        self.overlayView = CaptureOverlayView(
            frame: NSRect(origin: .zero, size: screen.frame.size),
            screenFrame: screen.frame,
            frozenImage: frozenImage,
            mode: mode,
            windows: windows,
            onComplete: onComplete,
            onCancel: onCancel
        )

        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        level = .screenSaver
        isOpaque = (frozenImage != nil)
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = overlayView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func updateMode(_ mode: ScreenshotMode) {
        overlayView.updateMode(mode)
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // Esc
            onCancel()
        case 18: // 1
            onSelectModeShortcut(.area)
        case 19: // 2
            onSelectModeShortcut(.window)
        case 20: // 3
            onSelectModeShortcut(.fullscreen)
        case 21: // 4
            onSelectModeShortcut(.delayed3s)
        case 36, 49, 76: // Return / Space
            if overlayView.mode == .fullscreen {
                if let frozenImage {
                    onComplete(.frozenImage(frozenImage))
                } else {
                    onComplete(.fullscreen)
                }
            } else if overlayView.mode == .delayed3s {
                onComplete(.delayed3s)
            }
        default:
            super.keyDown(with: event)
        }
    }
}

@MainActor
private final class CaptureOverlayView: NSView {
    private(set) var mode: ScreenshotMode
    private let screenFrame: NSRect
    private let frozenImage: CGImage?
    private let windows: [WindowSnapshot]
    private let onComplete: (ScreenshotCaptureTarget) -> Void
    private let onCancel: () -> Void

    private var dragStartPoint: NSPoint?
    private var currentSelectionRect: NSRect?
    private var hoveredWindow: WindowSnapshot?
    private var trackingAreaRef: NSTrackingArea?

    init(
        frame: NSRect,
        screenFrame: NSRect,
        frozenImage: CGImage?,
        mode: ScreenshotMode,
        windows: [WindowSnapshot],
        onComplete: @escaping (ScreenshotCaptureTarget) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.screenFrame = screenFrame
        self.frozenImage = frozenImage
        self.mode = mode
        self.windows = windows
        self.onComplete = onComplete
        self.onCancel = onCancel
        super.init(frame: frame)
        applyCursor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateMode(_ newMode: ScreenshotMode) {
        mode = newMode
        dragStartPoint = nil
        currentSelectionRect = nil
        hoveredWindow = nil
        applyCursor()
        if newMode == .window {
            updateHoveredWindow(atScreenPoint: NSEvent.mouseLocation)
        }
        needsDisplay = true
    }

    private func applyCursor() {
        switch mode {
        case .area:
            NSCursor.crosshair.set()
        case .window, .fullscreen, .delayed3s:
            NSCursor.pointingHand.set()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func rightMouseDown(with event: NSEvent) {
        onCancel()
    }

    override func mouseMoved(with event: NSEvent) {
        applyCursor()
        if mode == .window {
            updateHoveredWindow(atScreenPoint: NSEvent.mouseLocation)
        }
    }

    override func mouseDown(with event: NSEvent) {
        switch mode {
        case .area:
            let pt = convert(event.locationInWindow, from: nil)
            dragStartPoint = pt
            currentSelectionRect = NSRect(origin: pt, size: .zero)
            needsDisplay = true

        case .window:
            updateHoveredWindow(atScreenPoint: NSEvent.mouseLocation)
            if let hoveredWindow {
                let localRect = NSRect(
                    x: hoveredWindow.appKitFrame.origin.x - screenFrame.origin.x,
                    y: hoveredWindow.appKitFrame.origin.y - screenFrame.origin.y,
                    width: hoveredWindow.appKitFrame.width,
                    height: hoveredWindow.appKitFrame.height
                ).intersection(bounds)
                let fallback = cropFrozenImage(localAppKitRect: localRect)
                // Always prefer ScreenCaptureKit desktopIndependentWindow so overlapping windows
                // above the target window are never captured; fallback only if window ID fails.
                onComplete(.window(hoveredWindow.id, fallback: fallback))
            } else if let frozenImage {
                onComplete(.frozenImage(frozenImage))
            } else {
                onComplete(.fullscreen)
            }

        case .fullscreen:
            if let frozenImage {
                onComplete(.frozenImage(frozenImage))
            } else {
                onComplete(.fullscreen)
            }

        case .delayed3s:
            onComplete(.delayed3s)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard mode == .area, let start = dragStartPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        let rect = NSRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        )
        currentSelectionRect = rect
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard mode == .area, let localRect = currentSelectionRect else { return }
        dragStartPoint = nil

        guard localRect.width >= 6 && localRect.height >= 6 else {
            currentSelectionRect = nil
            needsDisplay = true
            return
        }

        // Crop directly from the frozen Retina CGImage if available (instant & preserves menus!).
        if let cropped = cropFrozenImage(localAppKitRect: localRect) {
            onComplete(.frozenImage(cropped))
            return
        }

        let globalAppKitRect = NSRect(
            x: screenFrame.origin.x + localRect.origin.x,
            y: screenFrame.origin.y + localRect.origin.y,
            width: localRect.width,
            height: localRect.height
        )
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screenFrame.height
        let cgRect = CGRect(
            x: globalAppKitRect.origin.x,
            y: primaryHeight - globalAppKitRect.maxY,
            width: globalAppKitRect.width,
            height: globalAppKitRect.height
        )
        onComplete(.rect(cgRect))
    }

    private func cropFrozenImage(localAppKitRect: NSRect) -> CGImage? {
        guard let frozenImage, bounds.width > 0, bounds.height > 0 else { return nil }
        let scaleX = CGFloat(frozenImage.width) / bounds.width
        let scaleY = CGFloat(frozenImage.height) / bounds.height
        // CGImage.cropping uses top-left origin while NSView bounds uses bottom-left origin.
        let cropRect = CGRect(
            x: localAppKitRect.minX * scaleX,
            y: (bounds.height - localAppKitRect.maxY) * scaleY,
            width: localAppKitRect.width * scaleX,
            height: localAppKitRect.height * scaleY
        ).integral
        guard cropRect.width >= 2, cropRect.height >= 2 else { return nil }
        return frozenImage.cropping(to: cropRect)
    }

    private func updateHoveredWindow(atScreenPoint point: NSPoint) {
        let match = windows.first { $0.appKitFrame.contains(point) }
        if match?.id != hoveredWindow?.id {
            hoveredWindow = match
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Draw frozen desktop snapshot as background if available.
        if let frozenImage {
            ctx.draw(frozenImage, in: bounds)
        }

        // Apply subtle dim scrim across the screen.
        NSColor.black.withAlphaComponent(0.28).setFill()
        bounds.fill()

        switch mode {
        case .area:
            if let rect = currentSelectionRect, rect.width > 1, rect.height > 1 {
                drawCutout(rect: rect, in: ctx, borderColor: .white, showSizeBadge: true)
            }

        case .window:
            if let win = hoveredWindow {
                let localRect = NSRect(
                    x: win.appKitFrame.origin.x - screenFrame.origin.x,
                    y: win.appKitFrame.origin.y - screenFrame.origin.y,
                    width: win.appKitFrame.width,
                    height: win.appKitFrame.height
                )
                drawCutout(rect: localRect, in: ctx, borderColor: .controlAccentColor, showSizeBadge: false)
            }

        case .fullscreen, .delayed3s:
            let hint = mode == .fullscreen ? "点击任意位置立即截全屏 · Esc 取消" : "点击任意位置开始 3 秒倒计时截屏 · Esc 取消"
            drawCenterHint(hint)
        }
    }

    private func drawCutout(rect: NSRect, in ctx: CGContext, borderColor: NSColor, showSizeBadge: Bool) {
        if let frozenImage {
            // Re-draw crisp un-dimmed frozen image inside the selected rectangle!
            ctx.saveGState()
            ctx.clip(to: rect)
            ctx.draw(frozenImage, in: bounds)
            ctx.restoreGState()
        } else {
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(rect: rect).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
        }

        borderColor.setStroke()
        let border = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1.5
        border.stroke()

        if showSizeBadge {
            let label = "\(Int(rect.width)) × \(Int(rect.height))" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let textSize = label.size(withAttributes: attrs)
            let pillSize = NSSize(width: textSize.width + 12, height: textSize.height + 6)
            var pillOrigin = NSPoint(x: rect.minX, y: rect.maxY + 6)
            if pillOrigin.y + pillSize.height > bounds.maxY - 8 {
                pillOrigin.y = rect.minY - pillSize.height - 6
            }
            let pillRect = NSRect(origin: pillOrigin, size: pillSize)
            NSColor.black.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: 5, yRadius: 5).fill()
            label.draw(
                at: NSPoint(x: pillRect.minX + 6, y: pillRect.minY + 3),
                withAttributes: attrs
            )
        }
    }

    private func drawCenterHint(_ text: String) {
        let str = text as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = str.size(withAttributes: attrs)
        let pill = NSRect(
            x: bounds.midX - size.width / 2 - 16,
            y: bounds.midY - size.height / 2 - 10,
            width: size.width + 32,
            height: size.height + 20
        )
        NSColor.black.withAlphaComponent(0.68).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 12, yRadius: 12).fill()
        str.draw(at: NSPoint(x: pill.minX + 16, y: pill.minY + 10), withAttributes: attrs)
    }
}

// MARK: - Top-Center Floating Liquid Glass Mode Bar

@MainActor
private final class ScreenshotBarPanel: NSPanel {
    private static let barSize = NSSize(width: 400, height: 64)

    private var selectedMode: ScreenshotMode
    private var onSelectMode: (ScreenshotMode) -> Void
    private var onCancel: () -> Void
    private var hostingView: NSHostingView<ScreenshotBarContentView>?

    init(
        initialMode: ScreenshotMode,
        onSelectMode: @escaping (ScreenshotMode) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.selectedMode = initialMode
        self.onSelectMode = onSelectMode
        self.onCancel = onCancel

        let rect = NSRect(origin: .zero, size: Self.barSize)
        super.init(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true

        let hosting = NSHostingView(rootView: makeRootView())
        hosting.frame = rect
        hosting.autoresizingMask = [.width, .height]
        self.hostingView = hosting

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: rect)
            glass.cornerRadius = 28
            glass.style = .clear
            glass.tintColor = nil
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = true
            }
            glass.contentView = hosting
            contentView = glass
            return
        }
        #endif

        let glassBackdrop = LiquidGlassBackdropView(
            frame: rect,
            cornerRadius: 28,
            style: .crispGlass
        )
        glassBackdrop.setHostedView(hosting)
        contentView = glassBackdrop
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func showAtTopCenter(mode: ScreenshotMode) {
        selectedMode = mode
        hostingView?.rootView = makeRootView()

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        if let vf = screen?.visibleFrame {
            let x = vf.midX - Self.barSize.width / 2
            let y = vf.maxY - Self.barSize.height - 16
            setFrameOrigin(NSPoint(x: x, y: y))
        }
        orderFrontRegardless()
    }

    func updateSelectedMode(_ mode: ScreenshotMode) {
        selectedMode = mode
        hostingView?.rootView = makeRootView()
    }

    private func makeRootView() -> ScreenshotBarContentView {
        ScreenshotBarContentView(
            activeMode: selectedMode,
            onSelectMode: onSelectMode,
            onCancel: onCancel
        )
    }
}

private struct ScreenshotBarContentView: View {
    let activeMode: ScreenshotMode
    let onSelectMode: (ScreenshotMode) -> Void
    let onCancel: () -> Void

    @State private var hoveredMode: ScreenshotMode?

    var body: some View {
        HStack(spacing: 6) {
            ForEach(ScreenshotMode.allCases) { mode in
                let isSelected = (mode == activeMode)
                let isHovered = (mode == hoveredMode)

                Button {
                    onSelectMode(mode)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: mode.systemImage)
                            .font(.system(size: 16, weight: isSelected ? .semibold : .regular))
                        Text(mode.title)
                            .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                    }
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .frame(width: 78, height: 46)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(
                                isSelected
                                    ? Color.accentColor
                                    : Color.primary.opacity(isHovered ? 0.14 : 0.04)
                            )
                    )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredMode = hovering ? mode : (hoveredMode == mode ? nil : hoveredMode)
                }
                .help("\(mode.title)截屏（快捷键 \(mode.shortcutDigit)）")
            }

            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .help("取消 (Esc)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
