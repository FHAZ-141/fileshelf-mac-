import AppKit
import Foundation
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let showNotificationName = Notification.Name("com.fhaz.fileshelf.show")

    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private let hotKeyManager = HotKeyManager()
    private let shakeDetector = ShakeDetector()
    private let folderWatcher = FolderWatcher()
    private let floatingImageManager = FloatingImageManager()
    private let imageAnnotator = ImageAnnotatorController()
    private let updateChecker = UpdateChecker()
    private let settings = SettingsStore()
    private let store = ShelfStore()
    private var shelfPanel: ShelfPanel?
    private let screenshotController = ScreenshotSessionController()
    private var settingsWindow: NSWindow?

    private var toggleShelfMenuItem: NSMenuItem?
    private var screenshotMenuItem: NSMenuItem?
    private var pasteMenuItem: NSMenuItem?
    private var clearShelfItem: NSMenuItem?
    private var shiftTriggerItem: NSMenuItem?
    private var shakeTriggerItem: NSMenuItem?
    private var edgeTriggerItem: NSMenuItem?
    private var removeAfterDragItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if terminateIfAnotherInstanceRunning() {
            return
        }

        ShelfStore.cleanupCacheDirectory()

        let panel = ShelfPanel(
            store: store,
            onPinImage: { [weak self] url in
                self?.floatingImageManager.pinImage(at: url)
            },
            onAnnotateImage: { [weak self] url in
                self?.openImageAnnotator(for: url)
            },
            onCaptureScreenshot: { [weak self] in
                self?.presentScreenshotModeBar()
            },
            onOpenSettings: { [weak self] in
                self?.openSettingsWindow()
            },
            onCheckForUpdates: { [weak self] in
                self?.updateChecker.checkForUpdates(interactive: true)
            },
            onQuit: { [weak self] in
                self?.quitApp()
            }
        )
        self.shelfPanel = panel

        panel.onGlobalEscapeNeededChanged = { [weak self] needed in
            guard let self else { return }
            self.hotKeyManager.setTemporaryEscapeEnabled(needed) { [weak self] in
                self?.shelfPanel?.hideShelf()
            }
        }

        floatingImageManager.onOCRRequested = { [weak self] url, image in
            guard let self else { return }
            if FileManager.default.fileExists(atPath: url.path) {
                FileActions.recognizeText(fromURLs: [url], store: self.store)
            } else if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                FileActions.recognizeText(fromCGImage: cgImage, store: self.store)
            }
            self.showShelfBelowStatusItem()
        }

        folderWatcher.onNewFilesDetected = { [weak self] urls in
            guard let self else { return }
            let added = self.store.addLocalFiles(urls)
            if added > 0 {
                self.showShelfBelowStatusItem()
            }
        }

        settings.onChanged = { [weak self] in
            self?.syncSettingsToComponents()
        }
        settings.onHotKeysChanged = { [weak self] in
            self?.registerAllHotKeys()
        }
        settings.onWatchedFoldersChanged = { [weak self] in
            guard let self else { return }
            self.folderWatcher.updateWatchedPaths(self.settings.activeWatchedFolderPaths)
        }
        syncSettingsToComponents()
        folderWatcher.updateWatchedPaths(settings.activeWatchedFolderPaths)

        store.onItemsCountChanged = { [weak self] count in
            self?.updateStatusBadge(count: count)
            self?.shelfPanel?.handleItemsCountChanged(count)
        }

        setupStatusBar()
        registerAllHotKeys()

        shakeDetector.onTrigger = { [weak self] _ in
            guard let self, let panel = self.shelfPanel else { return }
            if !panel.isVisible || self.store.isEmpty {
                panel.showNearCursor(triggeredByDrag: true)
            } else {
                panel.orderFrontRegardless()
            }
        }
        shakeDetector.onTriggeredDragEnded = { [weak self] in
            self?.shelfPanel?.handleTriggeredDragEnded()
        }
        shakeDetector.start()

        observeSingleInstanceNotification()

        // Pre-warm ScreenCaptureKit display filters for instant freeze-frame `⇧⌘S` capture.
        ShelfStore.prewarmScreenshotFilters()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { _ in
            ShelfStore.prewarmScreenshotFilters()
        }

        // Silent background update check (throttled to once per 24 hours).
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { [weak self] in
            self?.updateChecker.checkForUpdates(interactive: false)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKeyManager.unregisterAll()
        shakeDetector.stop()
        folderWatcher.stopAll()
        floatingImageManager.closeAll()
        store.clearAll(recordInHistory: false)
        ShelfStore.cleanupCacheDirectory()
        DistributedNotificationCenter.default().removeObserver(self)
    }

    private func openImageAnnotator(for url: URL) {
        imageAnnotator.openAnnotator(for: url) { [weak self] savedURL, displayName in
            guard let self else { return }
            if self.settings.copyScreenshotToClipboard, let img = NSImage(contentsOf: savedURL) {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.writeObjects([img])
            }
            self.store.addCachedFile(at: savedURL, suggestedName: displayName)
            self.showShelfBelowStatusItem()
        }
    }

    private func registerAllHotKeys() {
        let results = hotKeyManager.register(bindings: settings.allHotKeyBindings) { [weak self] action in
            guard let self else { return }
            switch action {
            case .toggleShelf:
                self.shelfPanel?.toggleNearCursor()
            case .screenshot:
                self.presentScreenshotModeBar()
            case .importClipboard:
                self.importFromClipboard()
            }
        }
        settings.hotKeyResults = results
        updateMenuShortcutLabels()
    }

    private func updateMenuShortcutLabels() {
        toggleShelfMenuItem?.title = "显示 / 隐藏暂存架 (\(settings.toggleShelfHotKey.displayString))"
        screenshotMenuItem?.title = "快捷截屏入架 (\(settings.screenshotHotKey.displayString))"
        pasteMenuItem?.title = "从剪贴板一键入架 (\(settings.clipboardHotKey.displayString))"
    }

    private func syncSettingsToComponents() {
        shakeDetector.apply(settings: settings)
        store.removeAfterDragOut = settings.removeAfterDragOut
        store.materialStyle = settings.materialStyle
        store.customActions = settings.customActions
        shelfPanel?.autoHideWhenEmpty = settings.autoHideWhenEmpty
        shelfPanel?.materialStyle = settings.materialStyle
        shelfPanel?.crystalOpacity = settings.crystalOpacity

        shiftTriggerItem?.state = settings.shiftTriggerEnabled ? .on : .off
        shakeTriggerItem?.state = settings.shakeEnabled ? .on : .off
        edgeTriggerItem?.state = settings.edgeTriggerEnabled ? .on : .off
        removeAfterDragItem?.state = settings.removeAfterDragOut ? .on : .off
    }

    private func terminateIfAnotherInstanceRunning() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != currentPID }

        if !running.isEmpty {
            DistributedNotificationCenter.default().postNotificationName(
                Self.showNotificationName,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            NSApplication.shared.terminate(nil)
            return true
        }
        return false
    }

    private func observeSingleInstanceNotification() {
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleExternalShowRequest),
            name: Self.showNotificationName,
            object: nil
        )
    }

    @objc private func handleExternalShowRequest() {
        showShelfBelowStatusItem()
    }

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.statusItem = item

        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusBarClick)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        updateStatusBadge(count: 0)

        let menu = NSMenu()

        let toggleItem = NSMenuItem(
            title: "显示 / 隐藏暂存架",
            action: #selector(toggleShelfFromMenu),
            keyEquivalent: ""
        )
        toggleItem.target = self
        self.toggleShelfMenuItem = toggleItem
        menu.addItem(toggleItem)

        let screenshotItem = NSMenuItem(
            title: "快捷截屏入架",
            action: #selector(captureScreenshotFromMenu),
            keyEquivalent: ""
        )
        screenshotItem.target = self
        self.screenshotMenuItem = screenshotItem
        menu.addItem(screenshotItem)

        let pasteItem = NSMenuItem(
            title: "从剪贴板一键入架",
            action: #selector(importFromClipboard),
            keyEquivalent: ""
        )
        pasteItem.target = self
        self.pasteMenuItem = pasteItem
        menu.addItem(pasteItem)

        let clearItem = NSMenuItem(
            title: "清空暂存架",
            action: #selector(clearShelfFromMenu),
            keyEquivalent: ""
        )
        clearItem.target = self
        clearItem.isEnabled = false
        self.clearShelfItem = clearItem
        menu.addItem(clearItem)

        menu.addItem(.separator())

        let shiftItem = NSMenuItem(
            title: "拖拽时按 ⇧ Shift 唤出",
            action: #selector(toggleShiftTrigger),
            keyEquivalent: ""
        )
        shiftItem.target = self
        shiftItem.state = settings.shiftTriggerEnabled ? .on : .off
        self.shiftTriggerItem = shiftItem
        menu.addItem(shiftItem)

        let shakeItem = NSMenuItem(
            title: "拖拽时晃动光标唤出",
            action: #selector(toggleShakeTrigger),
            keyEquivalent: ""
        )
        shakeItem.target = self
        shakeItem.state = settings.shakeEnabled ? .on : .off
        self.shakeTriggerItem = shakeItem
        menu.addItem(shakeItem)

        let edgeItem = NSMenuItem(
            title: "拖拽贴近屏边唤出",
            action: #selector(toggleEdgeTrigger),
            keyEquivalent: ""
        )
        edgeItem.target = self
        edgeItem.state = settings.edgeTriggerEnabled ? .on : .off
        self.edgeTriggerItem = edgeItem
        menu.addItem(edgeItem)

        let removeAfterDrag = NSMenuItem(
            title: "拖出成功后自动移除",
            action: #selector(toggleRemoveAfterDrag),
            keyEquivalent: ""
        )
        removeAfterDrag.target = self
        removeAfterDrag.state = settings.removeAfterDragOut ? .on : .off
        self.removeAfterDragItem = removeAfterDrag
        menu.addItem(removeAfterDrag)

        menu.addItem(.separator())

        let settingsMenuItem = NSMenuItem(
            title: "偏好设置…",
            action: #selector(openSettingsWindow),
            keyEquivalent: ","
        )
        settingsMenuItem.target = self
        menu.addItem(settingsMenuItem)

        let updateMenuItem = NSMenuItem(
            title: "检查更新…",
            action: #selector(checkForUpdatesFromMenu),
            keyEquivalent: ""
        )
        updateMenuItem.target = self
        menu.addItem(updateMenuItem)

        let quitItem = NSMenuItem(title: "退出 FileShelf", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        self.statusMenu = menu
        updateMenuShortcutLabels()
    }

    @objc private func handleStatusBarClick() {
        guard let event = NSApp.currentEvent else {
            toggleShelfBelowStatusItem()
            return
        }
        let isRightClick = event.type == .rightMouseUp
            || event.modifierFlags.contains(.control)

        if isRightClick, let statusMenu, let statusItem {
            statusItem.menu = statusMenu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            toggleShelfBelowStatusItem()
        }
    }

    private func toggleShelfBelowStatusItem() {
        if let anchorRect = statusItem?.button?.window?.frame {
            shelfPanel?.toggleBelowStatusItem(anchorRect: anchorRect)
        } else {
            shelfPanel?.toggleNearCursor()
        }
    }

    private func showShelfBelowStatusItem() {
        if let anchorRect = statusItem?.button?.window?.frame {
            shelfPanel?.showBelowStatusItem(anchorRect: anchorRect)
        } else {
            shelfPanel?.showNearCursor()
        }
    }

    private func presentScreenshotModeBar() {
        if screenshotController.isActive {
            screenshotController.endSession()
            return
        }
        if shelfPanel?.isVisible == true {
            shelfPanel?.hideShelf()
        }

        // Freeze-frame capture using pre-warmed display filters BEFORE activating FileShelf.
        Task { @MainActor [weak self] in
            let snapshots = await ShelfStore.captureFrozenDisplays()
            guard let self else { return }
            self.screenshotController.beginSession(
                rememberedMode: self.settings.lastScreenshotMode,
                frozenSnapshots: snapshots,
                onModeChanged: { [weak self] mode in
                    self?.settings.lastScreenshotMode = mode
                },
                onCaptureTarget: { [weak self] mode, target in
                    self?.runScreenshot(mode: mode, target: target)
                },
                onCancel: {}
            )
        }
    }

    private func runScreenshot(mode: ScreenshotMode, target: ScreenshotCaptureTarget) {
        settings.lastScreenshotMode = mode
        shelfPanel?.hideShelf()

        let delay: TimeInterval = {
            if case .frozenImage = target { return 0.0 }
            return 0.08
        }()

        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.store.captureScreenshot(
                target: target,
                copyToClipboard: self.settings.copyScreenshotToClipboard
            ) { [weak self] captured in
                guard let self else { return }
                if captured {
                    self.showShelfBelowStatusItem()
                }
            }
        }
    }

    private func updateStatusBadge(count: Int) {
        guard let button = statusItem?.button else { return }
        if let image = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: "FileShelf") {
            image.isTemplate = true
            button.image = image
            button.imagePosition = count > 0 ? .imageLeading : .imageOnly
        }
        button.title = count > 0 ? " \(count)" : ""
        button.toolTip = count > 0
            ? "FileShelf (\(count) 项暂存) · 左键切换 / 右键菜单"
            : "FileShelf · 左键切换 / 右键菜单"
        clearShelfItem?.isEnabled = count > 0
    }

    @objc private func openSettingsWindow() {
        if let window = settingsWindow {
            NSApplication.shared.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let view = SettingsView(
            settings: settings,
            onCheckForUpdates: { [weak self] in
                self?.updateChecker.checkForUpdates(interactive: true)
            }
        )
        let hostingController = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "FileShelf 偏好设置"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        self.settingsWindow = window

        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func toggleShelfFromMenu() {
        toggleShelfBelowStatusItem()
    }

    @objc private func captureScreenshotFromMenu() {
        presentScreenshotModeBar()
    }

    @objc private func importFromClipboard() {
        let added = store.importFromPasteboard(.general)
        if added > 0 || shelfPanel?.isVisible == false {
            showShelfBelowStatusItem()
        }
    }

    @objc private func clearShelfFromMenu() {
        store.clearAll()
    }

    @objc private func toggleShiftTrigger() {
        settings.shiftTriggerEnabled.toggle()
    }

    @objc private func toggleShakeTrigger() {
        settings.shakeEnabled.toggle()
    }

    @objc private func toggleEdgeTrigger() {
        settings.edgeTriggerEnabled.toggle()
    }

    @objc private func toggleRemoveAfterDrag() {
        settings.removeAfterDragOut.toggle()
    }

    @objc private func checkForUpdatesFromMenu() {
        updateChecker.checkForUpdates(interactive: true)
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
