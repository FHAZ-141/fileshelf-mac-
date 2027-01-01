import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    let onCheckForUpdates: () -> Void

    @State private var showAdvanced = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                hotKeysSection
                triggerSection
                behaviorSection
                advancedSection
                footerRow
            }
            .padding(18)
        }
        .frame(width: 420, height: showAdvanced ? 600 : 480)
    }

    private var hotKeysSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                hotKeyRow(
                    action: .screenshot,
                    binding: $settings.screenshotHotKey
                )
                hotKeyRow(
                    action: .toggleShelf,
                    binding: $settings.toggleShelfHotKey
                )
                hotKeyRow(
                    action: .importClipboard,
                    binding: $settings.clipboardHotKey
                )

                Divider()

                Toggle("截屏后同时复制到剪贴板（可直接 ⌘V 粘贴）", isOn: $settings.copyScreenshotToClipboard)
                    .font(.system(size: 12))
            }
            .padding(6)
        } label: {
            Label("快捷键与截屏（点击按钮可自定义）", systemImage: "keyboard")
                .font(.system(size: 12, weight: .semibold))
        }
    }

    private var triggerSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("拖拽时晃动光标唤出", isOn: $settings.shakeEnabled)
                    .font(.system(size: 13, weight: .medium))

                if settings.shakeEnabled {
                    HStack {
                        Text("灵敏度")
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
                        .frame(width: 180)
                    }
                }

                Divider()

                Toggle("拖拽贴近左右屏边唤出", isOn: $settings.edgeTriggerEnabled)
                    .font(.system(size: 13, weight: .medium))

                if settings.edgeTriggerEnabled {
                    HStack {
                        Text("边缘宽度")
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
    }

    private var behaviorSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("拖出成功后自动移除并收起", isOn: $settings.removeAfterDragOut)
                    .font(.system(size: 12.5))

                Toggle("拖空最后一项后自动隐藏架子", isOn: $settings.autoHideWhenEmpty)
                    .font(.system(size: 12.5))

                Toggle("使用纯色半透明材质（毛玻璃兜底）", isOn: $settings.useSolidFallbackMaterial)
                    .font(.system(size: 12.5))
            }
            .padding(6)
        } label: {
            Label("悬浮架行为", systemImage: "slider.horizontal.3")
                .font(.system(size: 12, weight: .semibold))
        }
    }

    private var advancedSection: some View {
        DisclosureGroup("高级参数微调", isExpanded: $showAdvanced) {
            VStack(alignment: .leading, spacing: 10) {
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
            .padding(.top, 8)
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 4)
    }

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
        .padding(.horizontal, 4)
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
            if event.keyCode == 53 { // Escape cancels recording
                stopRecording()
                return nil
            }
            let modifiers = HotKeyBinding.carbonModifiers(from: event.modifierFlags)
            guard modifiers != 0 else {
                // Require at least one modifier key (⌘/⌥/⌃/⇧) so normal typing isn't hijacked.
                return nil
            }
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
