import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    let onCheckForUpdates: () -> Void

    @State private var showAdvanced = false

    var body: some View {
        VStack(spacing: 0) {
            TabView {
                generalTab
                    .tabItem {
                        Label("通用与唤出", systemImage: "slider.horizontal.3")
                    }

                hotKeysTab
                    .tabItem {
                        Label("快捷键与截屏", systemImage: "keyboard")
                    }

                watchedFoldersTab
                    .tabItem {
                        Label("监控文件夹", systemImage: "folder.badge.gearshape")
                    }
            }
            .padding(.top, 10)
            .padding(.horizontal, 14)

            Divider()
                .opacity(0.3)

            footerRow
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .frame(width: 470, height: 410)
    }

    // MARK: - Tab 1: General & Trigger

    private var generalTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("登录 macOS 时自动启动 FileShelf", isOn: $settings.launchAtLogin)
                            .font(.system(size: 12.5))

                        Toggle("拖出成功后自动移除卡片", isOn: $settings.removeAfterDragOut)
                            .font(.system(size: 12.5))

                        Toggle("文件处理完变空后自动隐藏架子", isOn: $settings.autoHideWhenEmpty)
                            .font(.system(size: 12.5))

                        Toggle("使用纯色半透明材质（毛玻璃兜底）", isOn: $settings.useSolidFallbackMaterial)
                            .font(.system(size: 12.5))
                    }
                    .padding(6)
                } label: {
                    Label("常规行为", systemImage: "gearshape")
                        .font(.system(size: 12, weight: .semibold))
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("拖拽时晃动光标唤出", isOn: $settings.shakeEnabled)
                            .font(.system(size: 12.5, weight: .medium))

                        if settings.shakeEnabled {
                            HStack {
                                Text("晃动灵敏度")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Picker("", selection: Binding(
                                    get: {
                                        let preset = settings.currentShakePreset
                                        return preset == .custom ? .medium : preset
                                    },
                                    set: { settings.applyShakePreset($0) }
                                )) {
                                    Text("低").tag(ShakeSensitivityPreset.low)
                                    Text("中").tag(ShakeSensitivityPreset.medium)
                                    Text("高").tag(ShakeSensitivityPreset.high)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 170)
                            }
                        }

                        Divider()

                        Toggle("拖拽贴近左右屏边唤出", isOn: $settings.edgeTriggerEnabled)
                            .font(.system(size: 12.5, weight: .medium))

                        if settings.edgeTriggerEnabled {
                            HStack {
                                Text("边缘触发宽度")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Picker("", selection: Binding(
                                    get: { settings.edgeThresholdPt >= 10 ? 12.0 : 6.0 },
                                    set: { settings.edgeThresholdPt = $0 }
                                )) {
                                    Text("标准").tag(6.0)
                                    Text("宽").tag(12.0)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 140)
                            }
                        }
                    }
                    .padding(6)
                } label: {
                    Label("鼠标 / 触控板唤出", systemImage: "hand.wave")
                        .font(.system(size: 12, weight: .semibold))
                }

                DisclosureGroup("高级参数微调", isExpanded: $showAdvanced) {
                    VStack(alignment: .leading, spacing: 8) {
                        sliderRow(
                            title: "单段最小位移",
                            valueText: "\(Int(settings.shakeMinSegmentPt)) pt",
                            value: $settings.shakeMinSegmentPt,
                            range: 8...30,
                            step: 1
                        )
                        sliderRow(
                            title: "晃动时间窗口",
                            valueText: "\(Int(settings.shakeWindowMs)) ms",
                            value: $settings.shakeWindowMs,
                            range: 200...600,
                            step: 25
                        )
                        HStack {
                            Text("方向反转次数")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Stepper(
                                "\(settings.shakeRequiredReversals) 次",
                                value: $settings.shakeRequiredReversals,
                                in: 2...5
                            )
                            .font(.system(size: 12, design: .monospaced))
                        }
                        sliderRow(
                            title: "屏边停留时间",
                            valueText: "\(Int(settings.edgeDwellMs)) ms",
                            value: $settings.edgeDwellMs,
                            range: 80...400,
                            step: 10
                        )
                    }
                    .padding(.top, 6)
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 4)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 4)
        }
    }

    // MARK: - Tab 2: HotKeys & Screenshot

    private var hotKeysTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    hotKeyRow(action: .screenshot, binding: $settings.screenshotHotKey)
                    hotKeyRow(action: .toggleShelf, binding: $settings.toggleShelfHotKey)
                    hotKeyRow(action: .importClipboard, binding: $settings.clipboardHotKey)
                }
                .padding(8)
            } label: {
                Label("全局快捷键（点击按钮直接录制）", systemImage: "command")
                    .font(.system(size: 12, weight: .semibold))
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("截屏后同时复制到剪贴板（可直接 ⌘V 粘贴）", isOn: $settings.copyScreenshotToClipboard)
                        .font(.system(size: 12.5))

                    HStack {
                        Text("默认记忆截屏模式")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $settings.lastScreenshotMode) {
                            ForEach(ScreenshotMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 240)
                    }
                }
                .padding(8)
            } label: {
                Label("截屏行为", systemImage: "camera.viewfinder")
                    .font(.system(size: 12, weight: .semibold))
            }

            Spacer()
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 4)
    }

    // MARK: - Tab 3: Watched Folders

    private var watchedFoldersTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("监控「下载」文件夹 (~/Downloads)", isOn: $settings.watchDownloads)
                        .font(.system(size: 12.5))
                    Toggle("监控「桌面」文件夹 (~/Desktop)", isOn: $settings.watchDesktop)
                        .font(.system(size: 12.5))
                }
                .padding(6)
            } label: {
                Label("常用目录（有新文件落盘时自动弹入架子）", systemImage: "tray.full")
                    .font(.system(size: 12, weight: .semibold))
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    if settings.customWatchedFolders.isEmpty {
                        Text("暂未添加自定义监控目录")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 14)
                    } else {
                        ScrollView {
                            VStack(spacing: 6) {
                                ForEach(settings.customWatchedFolders, id: \.self) { path in
                                    HStack {
                                        Image(systemName: "folder")
                                            .foregroundStyle(.secondary)
                                        Text((path as NSString).abbreviatingWithTildeInPath)
                                            .font(.system(size: 12, design: .monospaced))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Button {
                                            settings.removeCustomWatchedFolder(path)
                                        } label: {
                                            Image(systemName: "minus.circle.fill")
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                }
                            }
                        }
                        .frame(maxHeight: 96)
                    }

                    HStack {
                        Spacer()
                        Button {
                            chooseCustomFolder()
                        } label: {
                            Label("添加文件夹…", systemImage: "plus")
                        }
                        .controlSize(.small)
                    }
                }
                .padding(6)
            } label: {
                Label("自定义监控目录", systemImage: "folder.badge.plus")
                    .font(.system(size: 12, weight: .semibold))
            }

            Spacer()
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 4)
    }

    // MARK: - Footer & Helpers

    private var footerRow: some View {
        HStack(spacing: 8) {
            Text("FileShelf v\(UpdateChecker.currentVersion)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer()
            Button("检查更新") {
                onCheckForUpdates()
            }
            .controlSize(.small)
            Button("恢复默认") {
                settings.resetToDefaults()
            }
            .controlSize(.small)
        }
    }

    private func chooseCustomFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "监控此目录"
        if panel.runModal() == .OK, let url = panel.url {
            settings.addCustomWatchedFolder(url.path)
        }
    }

    private func hotKeyRow(action: HotKeyAction, binding: Binding<HotKeyBinding>) -> some View {
        HStack {
            Text(action.title)
                .font(.system(size: 12.5))
            Spacer()
            if let result = settings.hotKeyResults[action], case .conflict = result {
                Text("冲突")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.orange)
            }
            HotKeyRecorderButton(binding: binding)
        }
    }

    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(valueText)
                    .font(.system(size: 12, design: .monospaced))
            }
            Slider(value: value, in: range, step: step)
        }
    }
}

private struct HotKeyRecorderButton: View {
    @Binding var binding: HotKeyBinding
    @State private var isRecording = false
    @State private var localMonitor: Any?

    var body: some View {
        Button {
            if isRecording {
                stopRecording()
            } else {
                startRecording()
            }
        } label: {
            Text(isRecording ? "请按组合键…" : binding.displayString)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .frame(minWidth: 96)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isRecording ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isRecording ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        isRecording = true
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stopRecording()
                return nil
            }
            let modifiers = HotKeyBinding.carbonModifiers(from: event.modifierFlags)
            guard modifiers != 0 else { return nil }
            binding = HotKeyBinding(keyCode: UInt32(event.keyCode), carbonModifiers: modifiers)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor = localMonitor {
            NSEvent.removeMonitor(monitor)
            localMonitor = nil
        }
    }
}
