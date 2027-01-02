import Foundation
import ServiceManagement

enum ShelfMaterialStyle: String, CaseIterable, Identifiable, Sendable {
    case crispGlass
    case pureTranslucent
    case systemGlass

    var id: String { rawValue }

    var title: String {
        switch self {
        case .crispGlass: return "水晶玻璃"
        case .pureTranslucent: return "极速透明"
        case .systemGlass: return "系统液态"
        }
    }
}

enum ShakeSensitivityPreset: String, CaseIterable, Identifiable {
    case high
    case medium
    case low
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .high: return "高（灵敏）"
        case .medium: return "中（默认）"
        case .low: return "低（防误触）"
        case .custom: return "自定义"
        }
    }
}

enum ScreenshotMode: String, CaseIterable, Identifiable, Sendable {
    case area
    case window
    case fullscreen
    case delayed3s

    var id: String { rawValue }

    var title: String {
        switch self {
        case .area: return "区域"
        case .window: return "窗口"
        case .fullscreen: return "全屏"
        case .delayed3s: return "延时3秒"
        }
    }

    var systemImage: String {
        switch self {
        case .area: return "viewfinder"
        case .window: return "macwindow"
        case .fullscreen: return "display"
        case .delayed3s: return "timer"
        }
    }

    var shortcutDigit: String {
        switch self {
        case .area: return "1"
        case .window: return "2"
        case .fullscreen: return "3"
        case .delayed3s: return "4"
        }
    }
}

enum CustomActionKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case shellCommand
    case appleShortcut

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shellCommand: return "Shell 脚本 (zsh)"
        case .appleShortcut: return "macOS 快捷指令"
        }
    }
}

enum CustomActionOutputMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case none
    case copyAndAddText
    case addOutputFiles

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "仅后台执行"
        case .copyAndAddText: return "输出文本复制并入架"
        case .addOutputFiles: return "输出文件路径自动入架"
        }
    }
}

struct CustomAction: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String
    var kind: CustomActionKind
    var command: String
    var fileExtensions: String = "" // Comma-separated e.g. "png,jpg"; empty = all files
    var outputMode: CustomActionOutputMode = .copyAndAddText

    func matches(urls: [URL]) -> Bool {
        let allowed = fileExtensions
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { !$0.isEmpty }
        guard !allowed.isEmpty else { return !urls.isEmpty }
        return urls.contains { allowed.contains($0.pathExtension.lowercased()) }
    }

    static let defaultPresets: [CustomAction] = [
        CustomAction(
            name: "计算 SHA-256",
            kind: .shellCommand,
            command: "/usr/bin/shasum -a 256 \"$@\"",
            fileExtensions: "",
            outputMode: .copyAndAddText
        )
    ]
}

@MainActor
final class SettingsStore: ObservableObject {
    private enum Keys {
        static let shakeEnabled = "fileshelf.shakeEnabled"
        static let shakeMinSegmentPt = "fileshelf.shakeMinSegmentPt"
        static let shakeWindowMs = "fileshelf.shakeWindowMs"
        static let shakeRequiredReversals = "fileshelf.shakeRequiredReversals"
        static let edgeTriggerEnabled = "fileshelf.edgeTriggerEnabled"
        static let edgeDwellMs = "fileshelf.edgeDwellMs"
        static let edgeThresholdPt = "fileshelf.edgeThresholdPt"
        static let shiftTriggerEnabled = "fileshelf.shiftTriggerEnabled"
        static let removeAfterDragOut = "fileshelf.removeAfterDragOut"
        static let autoHideWhenEmpty = "fileshelf.autoHideWhenEmpty"
        static let materialStyle = "fileshelf.materialStyle"
        static let crystalOpacity = "fileshelf.crystalOpacity"
        static let customActions = "fileshelf.customActions"
        static let lastScreenshotMode = "fileshelf.lastScreenshotMode"
        static let copyScreenshotToClipboard = "fileshelf.copyScreenshotToClipboard"
        static let toggleShelfHotKey = "fileshelf.hotKey.toggleShelf"
        static let screenshotHotKey = "fileshelf.hotKey.screenshot"
        static let clipboardHotKey = "fileshelf.hotKey.importClipboard"
        static let watchDownloads = "fileshelf.watchDownloads"
        static let watchDesktop = "fileshelf.watchDesktop"
        static let customWatchedFolders = "fileshelf.customWatchedFolders"
    }

    private let defaults: UserDefaults

    @Published var shakeEnabled: Bool {
        didSet { defaults.set(shakeEnabled, forKey: Keys.shakeEnabled); onChanged?() }
    }
    @Published var shakeMinSegmentPt: Double {
        didSet { defaults.set(shakeMinSegmentPt, forKey: Keys.shakeMinSegmentPt); onChanged?() }
    }
    @Published var shakeWindowMs: Double {
        didSet { defaults.set(shakeWindowMs, forKey: Keys.shakeWindowMs); onChanged?() }
    }
    @Published var shakeRequiredReversals: Int {
        didSet { defaults.set(shakeRequiredReversals, forKey: Keys.shakeRequiredReversals); onChanged?() }
    }

    @Published var edgeTriggerEnabled: Bool {
        didSet { defaults.set(edgeTriggerEnabled, forKey: Keys.edgeTriggerEnabled); onChanged?() }
    }
    @Published var edgeDwellMs: Double {
        didSet { defaults.set(edgeDwellMs, forKey: Keys.edgeDwellMs); onChanged?() }
    }
    @Published var edgeThresholdPt: Double {
        didSet { defaults.set(edgeThresholdPt, forKey: Keys.edgeThresholdPt); onChanged?() }
    }
    @Published var shiftTriggerEnabled: Bool {
        didSet { defaults.set(shiftTriggerEnabled, forKey: Keys.shiftTriggerEnabled); onChanged?() }
    }

    @Published var removeAfterDragOut: Bool {
        didSet { defaults.set(removeAfterDragOut, forKey: Keys.removeAfterDragOut); onChanged?() }
    }
    @Published var autoHideWhenEmpty: Bool {
        didSet { defaults.set(autoHideWhenEmpty, forKey: Keys.autoHideWhenEmpty); onChanged?() }
    }
    @Published var materialStyle: ShelfMaterialStyle {
        didSet { defaults.set(materialStyle.rawValue, forKey: Keys.materialStyle); onChanged?() }
    }
    @Published var crystalOpacity: Double {
        didSet { defaults.set(crystalOpacity, forKey: Keys.crystalOpacity); onChanged?() }
    }
    @Published var customActions: [CustomAction] {
        didSet { saveCustomActions(customActions); onChanged?() }
    }

    @Published var lastScreenshotMode: ScreenshotMode {
        didSet { defaults.set(lastScreenshotMode.rawValue, forKey: Keys.lastScreenshotMode) }
    }
    @Published var copyScreenshotToClipboard: Bool {
        didSet { defaults.set(copyScreenshotToClipboard, forKey: Keys.copyScreenshotToClipboard) }
    }

    @Published var toggleShelfHotKey: HotKeyBinding {
        didSet { saveHotKey(toggleShelfHotKey, forKey: Keys.toggleShelfHotKey); onHotKeysChanged?() }
    }
    @Published var screenshotHotKey: HotKeyBinding {
        didSet { saveHotKey(screenshotHotKey, forKey: Keys.screenshotHotKey); onHotKeysChanged?() }
    }
    @Published var clipboardHotKey: HotKeyBinding {
        didSet { saveHotKey(clipboardHotKey, forKey: Keys.clipboardHotKey); onHotKeysChanged?() }
    }

    @Published var watchDownloads: Bool {
        didSet { defaults.set(watchDownloads, forKey: Keys.watchDownloads); onWatchedFoldersChanged?() }
    }
    @Published var watchDesktop: Bool {
        didSet { defaults.set(watchDesktop, forKey: Keys.watchDesktop); onWatchedFoldersChanged?() }
    }
    @Published var customWatchedFolders: [String] {
        didSet { defaults.set(customWatchedFolders, forKey: Keys.customWatchedFolders); onWatchedFoldersChanged?() }
    }

    @Published var launchAtLogin: Bool = false {
        didSet {
            guard !isSyncingLoginItem else { return }
            applyLaunchAtLogin(launchAtLogin)
        }
    }

    @Published var hotKeyResults: [HotKeyAction: HotKeyRegistrationResult] = [:]

    private var isSyncingLoginItem = false

    var onChanged: (() -> Void)?
    var onHotKeysChanged: (() -> Void)?
    var onWatchedFoldersChanged: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        self.shakeEnabled = defaults.object(forKey: Keys.shakeEnabled) as? Bool ?? true
        self.shakeMinSegmentPt = defaults.object(forKey: Keys.shakeMinSegmentPt) as? Double ?? 15.0
        self.shakeWindowMs = defaults.object(forKey: Keys.shakeWindowMs) as? Double ?? 350.0
        self.shakeRequiredReversals = defaults.object(forKey: Keys.shakeRequiredReversals) as? Int ?? 3

        self.edgeTriggerEnabled = defaults.object(forKey: Keys.edgeTriggerEnabled) as? Bool ?? true
        self.edgeDwellMs = defaults.object(forKey: Keys.edgeDwellMs) as? Double ?? 150.0
        self.edgeThresholdPt = defaults.object(forKey: Keys.edgeThresholdPt) as? Double ?? 6.0
        self.shiftTriggerEnabled = defaults.object(forKey: Keys.shiftTriggerEnabled) as? Bool ?? true

        self.removeAfterDragOut = defaults.object(forKey: Keys.removeAfterDragOut) as? Bool ?? true
        self.autoHideWhenEmpty = defaults.object(forKey: Keys.autoHideWhenEmpty) as? Bool ?? true
        let rawMaterial = defaults.string(forKey: Keys.materialStyle) ?? ShelfMaterialStyle.crispGlass.rawValue
        self.materialStyle = ShelfMaterialStyle(rawValue: rawMaterial) ?? .crispGlass
        self.crystalOpacity = defaults.object(forKey: Keys.crystalOpacity) as? Double ?? 0.56
        self.customActions = Self.loadCustomActions(defaults: defaults) ?? CustomAction.defaultPresets

        let rawMode = defaults.string(forKey: Keys.lastScreenshotMode) ?? ScreenshotMode.area.rawValue
        self.lastScreenshotMode = ScreenshotMode(rawValue: rawMode) ?? .area
        self.copyScreenshotToClipboard = defaults.object(forKey: Keys.copyScreenshotToClipboard) as? Bool ?? true

        self.toggleShelfHotKey = Self.loadHotKey(defaults: defaults, key: Keys.toggleShelfHotKey) ?? .defaultToggleShelf
        self.screenshotHotKey = Self.loadHotKey(defaults: defaults, key: Keys.screenshotHotKey) ?? .defaultScreenshot
        self.clipboardHotKey = Self.loadHotKey(defaults: defaults, key: Keys.clipboardHotKey) ?? .defaultImportClipboard

        self.watchDownloads = defaults.object(forKey: Keys.watchDownloads) as? Bool ?? false
        self.watchDesktop = defaults.object(forKey: Keys.watchDesktop) as? Bool ?? false
        self.customWatchedFolders = defaults.stringArray(forKey: Keys.customWatchedFolders) ?? []

        self.isSyncingLoginItem = true
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        self.isSyncingLoginItem = false
    }

    var activeWatchedFolderPaths: [String] {
        var paths: [String] = []
        if watchDownloads { paths.append("~/Downloads") }
        if watchDesktop { paths.append("~/Desktop") }
        paths.append(contentsOf: customWatchedFolders)
        return paths
    }

    func addCustomWatchedFolder(_ path: String) {
        guard !customWatchedFolders.contains(path) else { return }
        customWatchedFolders.append(path)
    }

    func removeCustomWatchedFolder(_ path: String) {
        customWatchedFolders.removeAll { $0 == path }
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Revert UI toggle if system registration failed (e.g. non-bundled debug run).
            isSyncingLoginItem = true
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            isSyncingLoginItem = false
        }
    }

    var allHotKeyBindings: [HotKeyAction: HotKeyBinding] {
        [
            .toggleShelf: toggleShelfHotKey,
            .screenshot: screenshotHotKey,
            .importClipboard: clipboardHotKey
        ]
    }

    var currentShakePreset: ShakeSensitivityPreset {
        if Int(shakeMinSegmentPt) == 10 && Int(shakeWindowMs) == 450 && shakeRequiredReversals == 2 {
            return .high
        }
        if Int(shakeMinSegmentPt) == 15 && Int(shakeWindowMs) == 350 && shakeRequiredReversals == 3 {
            return .medium
        }
        if Int(shakeMinSegmentPt) == 22 && Int(shakeWindowMs) == 300 && shakeRequiredReversals == 4 {
            return .low
        }
        return .custom
    }

    func applyShakePreset(_ preset: ShakeSensitivityPreset) {
        switch preset {
        case .high:
            shakeMinSegmentPt = 10
            shakeWindowMs = 450
            shakeRequiredReversals = 2
        case .medium:
            shakeMinSegmentPt = 15
            shakeWindowMs = 350
            shakeRequiredReversals = 3
        case .low:
            shakeMinSegmentPt = 22
            shakeWindowMs = 300
            shakeRequiredReversals = 4
        case .custom:
            break
        }
    }

    func addCustomAction(_ action: CustomAction) {
        customActions.append(action)
    }

    func removeCustomAction(id: UUID) {
        customActions.removeAll { $0.id == id }
    }

    func resetToDefaults() {
        shakeEnabled = true
        applyShakePreset(.medium)
        edgeTriggerEnabled = true
        edgeDwellMs = 150
        edgeThresholdPt = 6
        shiftTriggerEnabled = true
        removeAfterDragOut = true
        autoHideWhenEmpty = true
        materialStyle = .crispGlass
        crystalOpacity = 0.56
        lastScreenshotMode = .area
        copyScreenshotToClipboard = true
        toggleShelfHotKey = .defaultToggleShelf
        screenshotHotKey = .defaultScreenshot
        clipboardHotKey = .defaultImportClipboard
    }

    private func saveCustomActions(_ actions: [CustomAction]) {
        if let data = try? JSONEncoder().encode(actions) {
            defaults.set(data, forKey: Keys.customActions)
        }
    }

    private static func loadCustomActions(defaults: UserDefaults) -> [CustomAction]? {
        guard let data = defaults.data(forKey: Keys.customActions) else { return nil }
        return try? JSONDecoder().decode([CustomAction].self, from: data)
    }

    private func saveHotKey(_ binding: HotKeyBinding, forKey key: String) {
        if let data = try? JSONEncoder().encode(binding) {
            defaults.set(data, forKey: key)
        }
    }

    private static func loadHotKey(defaults: UserDefaults, key: String) -> HotKeyBinding? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(HotKeyBinding.self, from: data)
    }
}
