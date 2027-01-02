import AppKit
import QuickLookUI
import SwiftUI

enum ShelfDockEdge {
    case left
    case right
}

@MainActor
final class ShelfPanel: NSPanel {
    private static let emptySize = NSSize(width: 244, height: 206)
    private static let activeWidth: CGFloat = 408
    private static let minActiveHeight: CGFloat = 128
    private static let maxActiveHeight: CGFloat = 376
    private static let dockedSize = NSSize(width: 14, height: 108)
    private static let screenEdgeMargin: CGFloat = 12
    private static let autoDockSnapThreshold: CGFloat = 8
    private static let expandedCornerRadius: CGFloat = 20
    private static let dockedCornerRadius: CGFloat = 7

    let store: ShelfStore
    private let quickLookController = ShelfQuickLookController()
    private let dragView: ShelfDragView
    private var hostingView: NSHostingView<ShelfContentView>?
    private var trackingView: ShelfTrackingHostView
    #if compiler(>=6.2)
    private var directGlassViewStorage: AnyObject?
    #endif
    private var crystalContainerView: NSView?
    private var legacyEffectView: NSVisualEffectView?
    private var solidFallbackView: NSView?
    private var isPointerInside = false
    private var pendingHideWorkItem: DispatchWorkItem?
    private var isHidingAfterEmptied = false
    private var openedByDragGesture = false
    private var hadItemsSinceShown = false
    private var dockedEdge: ShelfDockEdge?

    var onGlobalEscapeNeededChanged: ((Bool) -> Void)?

    var autoHideWhenEmpty: Bool = true {
        didSet {
            if !autoHideWhenEmpty {
                cancelPendingHide()
            }
        }
    }

    var materialStyle: ShelfMaterialStyle = .crispGlass {
        didSet {
            guard materialStyle != oldValue else { return }
            applyContentSurface(cornerRadius: dockedEdge == nil ? Self.expandedCornerRadius : Self.dockedCornerRadius)
        }
    }

    var crystalOpacity: Double = 0.56 {
        didSet {
            legacyEffectView?.alphaValue = CGFloat(min(max(crystalOpacity, 0.20), 0.90))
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
        let initialRect = NSRect(origin: .zero, size: Self.emptySize)
        self.dragView = ShelfDragView(frame: initialRect, store: store)
        self.trackingView = ShelfTrackingHostView(frame: initialRect)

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
        // Allow non-activating panel to hold key-window status without activating the app,
        // keeping macOS 26/27 NSGlassEffectView in its crystal-clear refracting active state.
        becomesKeyOnlyIfNeeded = false
        animationBehavior = .utilityWindow

        trackingView.autoresizingMask = [.width, .height]
        trackingView.onHoverChanged = { [weak self] inside in
            self?.handleHoverChanged(inside)
        }
        trackingView.onDockedTap = { [weak self] in
            self?.undock(animated: true)
        }

        dragView.autoresizingMask = [.width, .height]
        dragView.onDragOutCompleted = { [weak self] succeeded in
            guard let self else { return }
            if succeeded && self.store.isEmpty && self.autoHideWhenEmpty && !self.store.isPinned && self.dockedEdge == nil {
                self.scheduleHide(after: 0.25, becauseEmptied: true)
            }
        }

        store.onLayoutSizeNeedsUpdate = { [weak self] in
            guard let self, self.dockedEdge == nil, !self.isHidingAfterEmptied else { return }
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

        trackingView.addSubview(dragView)
        applyContentSurface(cornerRadius: Self.expandedCornerRadius)
    }

    private func applyContentSurface(cornerRadius: CGFloat) {
        let boundsRect = NSRect(origin: .zero, size: frame.size)
        hasShadow = true
        // Pure translucent uses a dark tinted surface, so force darkAqua text contrast even in Light Mode.
        appearance = (materialStyle == .pureTranslucent) ? NSAppearance(named: .darkAqua) : nil

        #if compiler(>=6.2)
        if #available(macOS 26.0, *), materialStyle == .systemGlass {
            let glass: NSGlassEffectView
            if let existing = directGlassViewStorage as? NSGlassEffectView {
                glass = existing
            } else {
                glass = NSGlassEffectView(frame: boundsRect)
                glass.tintColor = nil
                glass.style = .clear
                if #available(macOS 27.0, *) {
                    glass.effectIsInteractive = true
                }
                glass.autoresizingMask = [.width, .height]
                directGlassViewStorage = glass
            }
            glass.frame = boundsRect
            glass.cornerRadius = cornerRadius
            if glass.contentView !== trackingView || trackingView.superview == nil {
                glass.contentView = nil
                trackingView.removeFromSuperview()
                trackingView.translatesAutoresizingMaskIntoConstraints = true
                trackingView.autoresizingMask = [.width, .height]
                trackingView.frame = boundsRect
                dragView.frame = trackingView.bounds
                glass.contentView = trackingView
            }
            if contentView !== glass {
                contentView = glass
            }
            contentView?.needsLayout = true
            contentView?.layoutSubtreeIfNeeded()
            invalidateShadow()
            return
        } else if #available(macOS 26.0, *), let glass = directGlassViewStorage as? NSGlassEffectView {
            glass.contentView = nil
        }
        #endif

        let targetHost: NSView
        if materialStyle == .pureTranslucent {
            let solid = solidFallbackView ?? {
                let v = NSView(frame: boundsRect)
                v.wantsLayer = true
                v.layer?.backgroundColor = NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.12, alpha: 0.78).cgColor
                v.layer?.masksToBounds = true
                v.autoresizingMask = [.width, .height]
                self.solidFallbackView = v
                return v
            }()
            solid.frame = boundsRect
            solid.layer?.cornerRadius = cornerRadius
            targetHost = solid
        } else {
            // Decouple backdrop from content: putting NSVisualEffectView as a sibling behind trackingView
            // lets us lower the frost opacity (0.46) for crystal clarity while keeping text & buttons 100% sharp
            // and completely immune to window-focus graying.
            let container = crystalContainerView ?? {
                let host = NSView(frame: boundsRect)
                host.wantsLayer = true
                host.layer?.backgroundColor = NSColor.clear.cgColor
                host.layer?.masksToBounds = true
                host.autoresizingMask = [.width, .height]

                let fx = NSVisualEffectView(frame: boundsRect)
                // `.underWindowBackground` avoids the gray/muddy tint of `.hudWindow`,
                // delivering clean optical blur without dimming when unfocused.
                fx.material = .underWindowBackground
                fx.blendingMode = .behindWindow
                fx.state = .active
                fx.isEmphasized = false
                fx.alphaValue = CGFloat(min(max(self.crystalOpacity, 0.20), 0.90))
                fx.translatesAutoresizingMaskIntoConstraints = false
                host.addSubview(fx)
                NSLayoutConstraint.activate([
                    fx.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                    fx.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                    fx.topAnchor.constraint(equalTo: host.topAnchor),
                    fx.bottomAnchor.constraint(equalTo: host.bottomAnchor)
                ])
                self.legacyEffectView = fx
                self.crystalContainerView = host
                return host
            }()
            container.frame = boundsRect
            container.layer?.cornerRadius = cornerRadius
            legacyEffectView?.state = .active
            targetHost = container
        }

        if contentView !== targetHost {
            contentView = targetHost
        }
        if trackingView.superview !== targetHost {
            trackingView.removeFromSuperview()
            // NSGlassEffectView sets translatesAutoresizingMaskIntoConstraints = false internally;
            // explicitly pin trackingView with Auto Layout so reparenting never collapses its frame.
            trackingView.translatesAutoresizingMaskIntoConstraints = false
            targetHost.addSubview(trackingView)
            NSLayoutConstraint.activate([
                trackingView.leadingAnchor.constraint(equalTo: targetHost.leadingAnchor),
                trackingView.trailingAnchor.constraint(equalTo: targetHost.trailingAnchor),
                trackingView.topAnchor.constraint(equalTo: targetHost.topAnchor),
                trackingView.bottomAnchor.constraint(equalTo: targetHost.bottomAnchor)
            ])
        }
        dragView.frame = trackingView.bounds
        targetHost.needsLayout = true
        targetHost.layoutSubtreeIfNeeded()
        invalidateShadow()
    }

    private func updateSurfaceCornerRadius(_ radius: CGFloat) {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = directGlassViewStorage as? NSGlassEffectView {
            glass.cornerRadius = radius
        }
        #endif
        crystalContainerView?.layer?.cornerRadius = radius
        solidFallbackView?.layer?.cornerRadius = radius
    }

    private func syncGlobalEscapeState() {
        let shouldCaptureEsc = isVisible && dockedEdge == nil && (store.isEmpty || isPointerInside)
        onGlobalEscapeNeededChanged?(shouldCaptureEsc)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        legacyEffectView?.state = .active
    }

    override func cancelOperation(_ sender: Any?) {
        hideShelf()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 { // Escape
            hideShelf()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            hideShelf()
            return
        }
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
                if dockedEdge == nil {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.isVisible, self.dockedEdge == nil, NSEvent.pressedMouseButtons == 0 else { return }
                        if !self.isKeyWindow {
                            self.makeKey()
                        }
                    }
                }
            }
            cancelPendingHide()
        } else if isVisible && hadItemsSinceShown && autoHideWhenEmpty && !store.isPinned && dockedEdge == nil {
            scheduleHide(after: 0.25, becauseEmptied: true)
        }
        syncGlobalEscapeState()
    }

    // MARK: - Show / Hide / Dock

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
        trackingView.isDockedMode = false
        updateSurfaceCornerRadius(Self.expandedCornerRadius)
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
        presentAnimated(fromOffsetY: 8, makeKey: true)
        syncGlobalEscapeState()
    }

    func showNearCursor(triggeredByDrag: Bool = false) {
        dockedEdge = nil
        store.isDockedToEdge = false
        trackingView.isDockedMode = false
        updateSurfaceCornerRadius(Self.expandedCornerRadius)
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
        presentAnimated(fromOffsetY: -6, makeKey: !triggeredByDrag)
        syncGlobalEscapeState()
    }

    private func presentAnimated(fromOffsetY offsetY: CGFloat, makeKey: Bool) {
        let wasVisible = isVisible
        if wasVisible {
            alphaValue = 1.0
            if makeKey {
                makeKeyAndOrderFront(nil)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isVisible, self.dockedEdge == nil, NSEvent.pressedMouseButtons == 0 else { return }
                    if !self.isKeyWindow {
                        self.makeKey()
                    }
                }
            } else {
                orderFrontRegardless()
            }
            return
        }

        let targetOrigin = frame.origin
        let startOrigin = NSPoint(x: targetOrigin.x, y: targetOrigin.y + offsetY)
        setFrameOrigin(startOrigin)
        alphaValue = 0.0
        if makeKey {
            makeKeyAndOrderFront(nil)
            // NSStatusBarButton click tracking can resign key on the same runloop turn;
            // re-assert key on the next tick so NSGlassEffectView reliably stays in active clear state.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isVisible, self.dockedEdge == nil, NSEvent.pressedMouseButtons == 0 else { return }
                if !self.isKeyWindow {
                    self.makeKey()
                }
            }
        } else {
            orderFrontRegardless()
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.17
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            animator().alphaValue = 1.0
            animator().setFrameOrigin(targetOrigin)
        }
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
        trackingView.isDockedMode = true
        applyContentSurface(cornerRadius: Self.dockedCornerRadius)
        syncGlobalEscapeState()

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
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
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
        trackingView.isDockedMode = false
        applyContentSurface(cornerRadius: Self.expandedCornerRadius)
        store.refreshAvailability()

        let activeScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        let targetSize = desiredPanelSize()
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
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                animator().setFrame(targetFrame, display: true)
            }
        } else {
            setFrame(targetFrame, display: true)
        }
        makeKeyAndOrderFront(nil)
        syncGlobalEscapeState()
    }

    func handleTriggeredDragEnded() {
        guard isVisible, openedByDragGesture, !store.isPinned, dockedEdge == nil else { return }
        scheduleHide(after: 0.8, becauseEmptied: false)
    }

    func hideShelf() {
        dockedEdge = nil
        store.isDockedToEdge = false
        trackingView.isDockedMode = false
        updateSurfaceCornerRadius(Self.expandedCornerRadius)
        openedByDragGesture = false
        hadItemsSinceShown = false
        cancelPendingHide()

        guard isVisible else {
            syncGlobalEscapeState()
            return
        }

        syncGlobalEscapeState()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.13
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.alphaValue < 0.05 else { return }
                self.orderOut(nil)
                self.alphaValue = 1.0
                self.syncGlobalEscapeState()
            }
        })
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

    private func desiredPanelSize() -> NSSize {
        if store.isEmpty {
            return Self.emptySize
        }

        // Compute tight height from BOTH left rows and right visible actions so there is zero empty fog!
        let allItems = store.allItems
        let fileURLs = allItems.compactMap { !$0.isMissing ? $0.fileURL : nil }
        let hasFiles = !fileURLs.isEmpty
        let hasImages = allItems.contains { FileActions.isImageItem($0) }
        let hasMatchingActions = hasFiles && store.customActions.contains { $0.matches(urls: fileURLs) }

        var rightButtonCount = 2 // 复制 + 清空
        if hasFiles { rightButtonCount += 3 } // 预览 + 打包 + 隔空
        if hasImages { rightButtonCount += 3 } // OCR + 贴图 + 图片
        if hasMatchingActions { rightButtonCount += 1 } // 动作
        let rightContentHeight = CGFloat(rightButtonCount) * 32.0 + 20.0

        var leftContentHeight: CGFloat = 16
        for group in store.groups {
            leftContentHeight += 58
            if group.isExpanded && group.isStack {
                leftContentHeight += CGFloat(group.items.count) * 34
            }
        }

        let headerHeight: CGFloat = 46
        let idealHeight = headerHeight + max(leftContentHeight, rightContentHeight)
        let clampedHeight = min(max(idealHeight, Self.minActiveHeight), Self.maxActiveHeight)
        return NSSize(width: Self.activeWidth, height: clampedHeight)
    }

    private func updateLayoutSize(animated: Bool) {
        guard dockedEdge == nil, !isHidingAfterEmptied else { return }
        let targetSize = desiredPanelSize()
        guard abs(frame.width - targetSize.width) > 1 || abs(frame.height - targetSize.height) > 1 else {
            return
        }

        let newOriginX = frame.maxX - targetSize.width
        let newOriginY = frame.maxY - targetSize.height
        var newOrigin = NSPoint(x: newOriginX, y: newOriginY)

        if let visibleFrame = (screen ?? NSScreen.main)?.visibleFrame {
            newOrigin = clamp(origin: newOrigin, size: targetSize, inside: visibleFrame, topMargin: 8)
        }

        let targetFrame = NSRect(origin: newOrigin, size: targetSize)
        if animated && isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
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
            if !isHidingAfterEmptied {
                cancelPendingHide()
            }
            if materialStyle == .systemGlass && !isKeyWindow && NSEvent.pressedMouseButtons == 0 {
                makeKey()
            }
        }
        syncGlobalEscapeState()
    }

    private func scheduleHide(after delay: TimeInterval, becauseEmptied: Bool) {
        cancelPendingHide()
        isHidingAfterEmptied = becauseEmptied
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.isVisible, self.store.isEmpty, !self.store.isPinned, self.dockedEdge == nil else {
                self?.isHidingAfterEmptied = false
                return
            }
            self.hideShelf()
        }
        pendingHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func cancelPendingHide() {
        isHidingAfterEmptied = false
        pendingHideWorkItem?.cancel()
        pendingHideWorkItem = nil
    }
}

@MainActor
private final class ShelfTrackingHostView: NSView {
    private var trackingAreaRef: NSTrackingArea?
    var isDockedMode: Bool = false
    var onHoverChanged: ((Bool) -> Void)?
    var onDockedTap: (() -> Void)?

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

/// Native macOS 26/27 Liquid Glass container (`NSGlassEffectView`) used by auxiliary HUD panels.
@MainActor
final class LiquidGlassBackdropView: NSView {
    private var cornerRadius: CGFloat
    private var materialStyle: ShelfMaterialStyle
    private weak var hostedView: NSView?

    #if compiler(>=6.2)
    private var glassViewStorage: AnyObject?
    #endif
    private let legacyEffectView: NSVisualEffectView
    private let solidFallbackView: NSView

    init(frame: NSRect, cornerRadius: CGFloat, style: ShelfMaterialStyle) {
        self.cornerRadius = cornerRadius
        self.materialStyle = style
        self.legacyEffectView = NSVisualEffectView(frame: frame)
        self.solidFallbackView = NSView(frame: frame)
        super.init(frame: frame)

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        legacyEffectView.material = .hudWindow
        legacyEffectView.blendingMode = .behindWindow
        legacyEffectView.state = .active
        legacyEffectView.wantsLayer = true
        legacyEffectView.layer?.cornerRadius = cornerRadius
        legacyEffectView.layer?.masksToBounds = true
        legacyEffectView.layer?.borderWidth = 0.75
        legacyEffectView.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        legacyEffectView.autoresizingMask = [.width, .height]

        solidFallbackView.wantsLayer = true
        solidFallbackView.layer?.backgroundColor = NSColor(calibratedWhite: 0.11, alpha: 0.92).cgColor
        solidFallbackView.layer?.cornerRadius = cornerRadius
        solidFallbackView.layer?.masksToBounds = true
        solidFallbackView.layer?.borderWidth = 0.75
        solidFallbackView.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        solidFallbackView.autoresizingMask = [.width, .height]

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: frame)
            glass.cornerRadius = cornerRadius
            glass.tintColor = nil
            glass.style = .clear
            glass.autoresizingMask = [.width, .height]
            addSubview(glass)
            glassViewStorage = glass
        }
        #endif

        addSubview(legacyEffectView)
        addSubview(solidFallbackView)
        applyMaterialStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setHostedView(_ view: NSView) {
        self.hostedView = view
        attachHostedViewToActiveSurface()
    }

    func setMaterialStyle(_ style: ShelfMaterialStyle) {
        guard materialStyle != style else { return }
        materialStyle = style
        applyMaterialStyle()
    }

    func setCornerRadius(_ radius: CGFloat) {
        cornerRadius = radius
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = glassViewStorage as? NSGlassEffectView {
            glass.cornerRadius = radius
        }
        #endif
        legacyEffectView.layer?.cornerRadius = radius
        solidFallbackView.layer?.cornerRadius = radius
    }

    private func applyMaterialStyle() {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = glassViewStorage as? NSGlassEffectView {
            switch materialStyle {
            case .systemGlass:
                glass.style = .clear
                glass.isHidden = false
                legacyEffectView.isHidden = true
                solidFallbackView.isHidden = true
            case .crispGlass:
                glass.isHidden = true
                legacyEffectView.isHidden = false
                solidFallbackView.isHidden = true
            case .pureTranslucent:
                glass.isHidden = true
                legacyEffectView.isHidden = true
                solidFallbackView.isHidden = false
            }
            attachHostedViewToActiveSurface()
            return
        }
        #endif

        switch materialStyle {
        case .crispGlass, .systemGlass:
            legacyEffectView.isHidden = false
            solidFallbackView.isHidden = true
        case .pureTranslucent:
            legacyEffectView.isHidden = true
            solidFallbackView.isHidden = false
        }
        attachHostedViewToActiveSurface()
    }

    private func attachHostedViewToActiveSurface() {
        guard let hostedView else { return }

        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = glassViewStorage as? NSGlassEffectView {
            if materialStyle == .systemGlass {
                if glass.contentView !== hostedView || hostedView.superview == nil {
                    glass.contentView = nil
                    hostedView.removeFromSuperview()
                    hostedView.frame = bounds
                    hostedView.autoresizingMask = [.width, .height]
                    glass.contentView = hostedView
                }
                return
            } else {
                glass.contentView = nil
            }
        }
        #endif

        let targetContainer: NSView = (materialStyle == .pureTranslucent) ? solidFallbackView : legacyEffectView
        if hostedView.superview !== targetContainer {
            hostedView.removeFromSuperview()
            hostedView.frame = bounds
            hostedView.autoresizingMask = [.width, .height]
            targetContainer.addSubview(hostedView)
        }
    }
}
