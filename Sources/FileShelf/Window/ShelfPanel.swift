import AppKit
import QuickLookUI
import SwiftUI

enum ShelfDockEdge {
    case left
    case right
}

@MainActor
final class ShelfPanel: NSPanel {
    private static let compactSize = NSSize(width: 236, height: 210)
    private static let expandedSize = NSSize(width: 416, height: 344)
    private static let dockedSize = NSSize(width: 14, height: 108)
    private static let screenEdgeMargin: CGFloat = 12
    private static let autoDockSnapThreshold: CGFloat = 8
    private static let cornerRadius: CGFloat = 18

    let store: ShelfStore
    private let quickLookController = ShelfQuickLookController()
    private let containerView: ShelfBackdropView
    private let dragView: ShelfDragView
    private var hostingView: NSHostingView<ShelfContentView>?
    private var isPointerInside = false
    private var pendingHideWorkItem: DispatchWorkItem?
    private var openedByDragGesture = false
    private var hadItemsSinceShown = false
    private var dockedEdge: ShelfDockEdge?

    var autoHideWhenEmpty: Bool = true {
        didSet {
            if !autoHideWhenEmpty {
                cancelPendingHide()
            }
        }
    }

    var useSolidFallbackMaterial: Bool = false {
        didSet {
            containerView.setFallbackMode(useSolidFallbackMaterial)
        }
    }

    init(
        store: ShelfStore,
        onPinImage: @escaping (URL) -> Void,
        onAnnotateImage: @escaping (URL) -> Void,
        onCaptureScreenshot: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onCheckForUpdates: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.store = store
        let initialRect = NSRect(origin: .zero, size: Self.compactSize)
        self.containerView = ShelfBackdropView(frame: initialRect, cornerRadius: Self.cornerRadius)
        self.dragView = ShelfDragView(frame: initialRect, store: store)

        super.init(
            contentRect: initialRect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        // Strictly do NOT combine .canJoinAllSpaces with .moveToActiveSpace.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .utilityWindow

        containerView.onHoverChanged = { [weak self] inside in
            self?.handleHoverChanged(inside)
        }
        containerView.onDockedTap = { [weak self] in
            self?.undock(animated: true)
        }

        dragView.translatesAutoresizingMaskIntoConstraints = false
        dragView.onDragOutCompleted = { [weak self] succeeded in
            guard let self else { return }
            if succeeded && self.store.isEmpty && self.autoHideWhenEmpty && !self.store.isPinned && self.dockedEdge == nil {
                self.scheduleHide(after: 0.35)
            }
        }

        store.onLayoutSizeNeedsUpdate = { [weak self] in
            guard let self, self.dockedEdge == nil else { return }
            self.updateLayoutSize(animated: true)
        }

        let rootView = ShelfContentView(
            store: store,
            onStartDrag: { [weak self] groupID, itemID, event in
                self?.dragView.startDragging(groupID: groupID, itemID: itemID, with: event)
            },
            onQuickLook: { [weak self] items in
                guard let self else { return }
                self.quickLookController.preview(items: items, from: self)
            },
            onPinImage: onPinImage,
            onAnnotateImage: onAnnotateImage,
            onDockToEdge: { [weak self] in
                self?.dockToNearestEdge(animated: true)
            },
            onUndock: { [weak self] in
                self?.undock(animated: true)
            },
            onCaptureScreenshot: onCaptureScreenshot,
            onImportClipboard: { [weak self] in
                self?.store.importFromPasteboard(.general)
            },
            onOpenSettings: onOpenSettings,
            onCheckForUpdates: onCheckForUpdates,
            onClose: { [weak self] in
                self?.hideShelf()
            },
            onQuit: onQuit
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        dragView.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: dragView.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: dragView.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: dragView.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: dragView.bottomAnchor)
        ])
        self.hostingView = hosting

        containerView.setHostedView(dragView)
        contentView = containerView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        hideShelf()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 && !store.isEmpty { // Spacebar -> Quick Look
            quickLookController.preview(items: store.allItems, from: self)
            return
        }
        super.keyDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        checkAutoDockAfterMove()
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = quickLookController
            panel.delegate = quickLookController
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }

    func handleItemsCountChanged(_ count: Int) {
        if count > 0 {
            if isVisible {
                hadItemsSinceShown = true
            }
            cancelPendingHide()
        } else if isVisible && hadItemsSinceShown && autoHideWhenEmpty && !store.isPinned && dockedEdge == nil {
            // Transitioned from non-empty -> empty (dragged out, deleted, or cleared):
            // user finished handling the items, so auto-hide cleanly.
            scheduleHide(after: 0.35)
        }
    }

    func toggleNearCursor() {
        if isVisible && dockedEdge == nil {
            hideShelf()
        } else {
            showNearCursor()
        }
    }

    func toggleBelowStatusItem(anchorRect: NSRect) {
        if isVisible && dockedEdge == nil {
            hideShelf()
        } else {
            showBelowStatusItem(anchorRect: anchorRect)
        }
    }

    func showBelowStatusItem(anchorRect: NSRect) {
        dockedEdge = nil
        store.isDockedToEdge = false
        containerView.isDockedMode = false
        openedByDragGesture = false
        hadItemsSinceShown = !store.isEmpty
        cancelPendingHide()
        store.refreshAvailability()
        updateLayoutSize(animated: false)

        let anchorCenter = NSPoint(x: anchorRect.midX, y: anchorRect.midY)
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(anchorCenter) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        let panelSize = frame.size
        var origin = NSPoint(
            x: anchorRect.midX - panelSize.width / 2,
            y: anchorRect.minY - panelSize.height - 8
        )

        if let visibleFrame = targetScreen?.visibleFrame {
            origin = clamp(origin: origin, size: panelSize, inside: visibleFrame, topMargin: 8)
        }

        setFrameOrigin(origin)
        alphaValue = 1.0
        orderFrontRegardless()
    }

    func showNearCursor(triggeredByDrag: Bool = false) {
        dockedEdge = nil
        store.isDockedToEdge = false
        containerView.isDockedMode = false
        openedByDragGesture = triggeredByDrag
        hadItemsSinceShown = !store.isEmpty
        cancelPendingHide()
        store.refreshAvailability()
        updateLayoutSize(animated: false)

        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        let panelSize = frame.size
        var origin = NSPoint(
            x: mouseLocation.x - panelSize.width / 2,
            y: mouseLocation.y - panelSize.height / 2
        )

        if let visibleFrame = targetScreen?.visibleFrame {
            origin = clamp(origin: origin, size: panelSize, inside: visibleFrame, topMargin: Self.screenEdgeMargin)
        }

        setFrameOrigin(origin)
        alphaValue = 1.0
        orderFrontRegardless()
    }

    func dockToNearestEdge(animated: Bool) {
        guard let activeScreen = screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let sf = activeScreen.frame
        let edge: ShelfDockEdge = (frame.midX < sf.midX) ? .left : .right
        dock(to: edge, on: activeScreen, animated: animated)
    }

    private func dock(to edge: ShelfDockEdge, on targetScreen: NSScreen, animated: Bool) {
        cancelPendingHide()
        dockedEdge = edge
        store.isDockedToEdge = true
        containerView.isDockedMode = true

        let sf = targetScreen.frame
        let vf = targetScreen.visibleFrame
        let targetSize = Self.dockedSize
        let x: CGFloat = (edge == .left) ? sf.minX : (sf.maxX - targetSize.width)
        let clampedY = min(
            max(frame.midY - targetSize.height / 2, vf.minY + 40),
            vf.maxY - targetSize.height - 40
        )
        let targetFrame = NSRect(origin: NSPoint(x: x, y: clampedY), size: targetSize)

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                animator().setFrame(targetFrame, display: true)
            }
        } else {
            setFrame(targetFrame, display: true)
        }
    }

    func undock(animated: Bool) {
        guard let edge = dockedEdge else { return }
        dockedEdge = nil
        store.isDockedToEdge = false
        containerView.isDockedMode = false
        store.refreshAvailability()

        let activeScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        let targetSize = store.prefersCompactLayout ? Self.compactSize : Self.expandedSize
        var origin: NSPoint
        if let vf = activeScreen?.visibleFrame {
            let x: CGFloat = (edge == .left)
                ? (vf.minX + Self.screenEdgeMargin)
                : (vf.maxX - targetSize.width - Self.screenEdgeMargin)
            let y = min(
                max(frame.midY - targetSize.height / 2, vf.minY + Self.screenEdgeMargin),
                vf.maxY - targetSize.height - Self.screenEdgeMargin
            )
            origin = NSPoint(x: x, y: y)
        } else {
            origin = frame.origin
        }

        let targetFrame = NSRect(origin: origin, size: targetSize)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().setFrame(targetFrame, display: true)
            }
        } else {
            setFrame(targetFrame, display: true)
        }
        orderFrontRegardless()
    }

    func handleTriggeredDragEnded() {
        guard isVisible, openedByDragGesture, !store.isPinned, dockedEdge == nil else { return }
        scheduleHide(after: 0.8)
    }

    func hideShelf() {
        dockedEdge = nil
        store.isDockedToEdge = false
        containerView.isDockedMode = false
        openedByDragGesture = false
        hadItemsSinceShown = false
        cancelPendingHide()
        orderOut(nil)
    }

    private func checkAutoDockAfterMove() {
        guard isVisible, dockedEdge == nil, let activeScreen = screen ?? NSScreen.main else { return }
        let sf = activeScreen.frame
        if frame.minX <= sf.minX + Self.autoDockSnapThreshold {
            dock(to: .left, on: activeScreen, animated: true)
        } else if frame.maxX >= sf.maxX - Self.autoDockSnapThreshold {
            dock(to: .right, on: activeScreen, animated: true)
        }
    }

    private func updateLayoutSize(animated: Bool) {
        guard dockedEdge == nil else { return }
        let targetSize = store.prefersCompactLayout ? Self.compactSize : Self.expandedSize
        guard abs(frame.width - targetSize.width) > 1 || abs(frame.height - targetSize.height) > 1 else {
            return
        }

        // Keep top-right corner anchored so the top-bar buttons stay under pointer/finger.
        let newOriginX = frame.maxX - targetSize.width
        let newOriginY = frame.maxY - targetSize.height
        var newOrigin = NSPoint(x: newOriginX, y: newOriginY)

        if let visibleFrame = (screen ?? NSScreen.main)?.visibleFrame {
            newOrigin = clamp(origin: newOrigin, size: targetSize, inside: visibleFrame, topMargin: 8)
        }

        let targetFrame = NSRect(origin: newOrigin, size: targetSize)
        if animated && isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                animator().setFrame(targetFrame, display: true)
            }
        } else {
            setFrame(targetFrame, display: true)
        }
    }

    private func clamp(origin: NSPoint, size: NSSize, inside visibleFrame: NSRect, topMargin: CGFloat) -> NSPoint {
        var result = origin
        let minX = visibleFrame.minX + Self.screenEdgeMargin
        let maxX = visibleFrame.maxX - size.width - Self.screenEdgeMargin
        let minY = visibleFrame.minY + Self.screenEdgeMargin
        let maxY = visibleFrame.maxY - size.height - topMargin

        if maxX >= minX {
            result.x = min(max(result.x, minX), maxX)
        }
        if maxY >= minY {
            result.y = min(max(result.y, minY), maxY)
        }
        return result
    }

    private func handleHoverChanged(_ inside: Bool) {
        isPointerInside = inside
        if inside {
            if dockedEdge != nil {
                undock(animated: true)
                return
            }
            store.refreshAvailability()
            cancelPendingHide()
        }
    }

    private func scheduleHide(after delay: TimeInterval) {
        cancelPendingHide()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.isVisible, self.store.isEmpty, !self.store.isPinned, self.dockedEdge == nil else { return }
            self.hideShelf()
        }
        pendingHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func cancelPendingHide() {
        pendingHideWorkItem?.cancel()
        pendingHideWorkItem = nil
    }
}

@MainActor
private final class ShelfBackdropView: NSView {
    private let effectView: NSVisualEffectView
    private let fallbackView: NSView
    private var trackingAreaRef: NSTrackingArea?

    var isDockedMode: Bool = false
    var onHoverChanged: ((Bool) -> Void)?
    var onDockedTap: (() -> Void)?

    init(frame: NSRect, cornerRadius: CGFloat) {
        self.effectView = NSVisualEffectView(frame: frame)
        self.fallbackView = NSView(frame: frame)
        super.init(frame: frame)

        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor

        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.autoresizingMask = [.width, .height]

        fallbackView.wantsLayer = true
        fallbackView.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 0.90).cgColor
        fallbackView.autoresizingMask = [.width, .height]
        fallbackView.isHidden = true

        addSubview(effectView)
        addSubview(fallbackView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setHostedView(_ view: NSView) {
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    func setFallbackMode(_ useFallback: Bool) {
        effectView.isHidden = useFallback
        fallbackView.isHidden = !useFallback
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
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
        if isDockedMode {
            onDockedTap?()
            return
        }
        super.mouseDown(with: event)
    }
}
