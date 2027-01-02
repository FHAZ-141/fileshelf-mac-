import AppKit
import SwiftUI

struct ShelfContentView: View {
    @ObservedObject var store: ShelfStore
    let onStartDrag: (UUID, UUID?, NSEvent) -> Void
    let onQuickLook: ([ShelfItem]) -> Void
    let onPinImage: (URL) -> Void
    let onAnnotateImage: (URL) -> Void
    let onDockToEdge: () -> Void
    let onUndock: () -> Void
    let onCaptureScreenshot: () -> Void
    let onImportClipboard: () -> Void
    let onOpenSettings: () -> Void
    let onCheckForUpdates: () -> Void
    let onClose: () -> Void
    let onQuit: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoverPoint: CGPoint?

    var body: some View {
        Group {
            if store.isDockedToEdge {
                dockedBreathingTab
            } else {
                VStack(spacing: 6) {
                    headerBar

                    if store.isEmpty {
                        emptyStateView
                    } else {
                        HStack(alignment: .top, spacing: 10) {
                            groupListView
                            rightActionRail
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(crystalGlassSheenOverlay)
        .overlay(crystalGlassBorderOverlay)
        .modifier(AlwaysActiveMaterialModifier())
        .onContinuousHover { phase in
            guard store.materialStyle == .crispGlass, !store.isDockedToEdge else {
                if hoverPoint != nil { hoverPoint = nil }
                return
            }
            switch phase {
            case .active(let location):
                hoverPoint = location
            case .ended:
                withAnimation(.easeOut(duration: 0.22)) {
                    hoverPoint = nil
                }
            }
        }
    }

    /// Curved glass top sheen + interactive pointer-following specular glow (0 idle CPU).
    @ViewBuilder
    private var crystalGlassSheenOverlay: some View {
        if store.materialStyle == .crispGlass && !store.isDockedToEdge {
            let isLight = (colorScheme == .light)
            ZStack {
                // Clean bright glass wash removes any gray cast on white/bright backdrops.
                (isLight ? Color.white.opacity(0.24) : Color.white.opacity(0.04))

                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(isLight ? 0.36 : 0.16), location: 0.0),
                        .init(color: Color.white.opacity(isLight ? 0.08 : 0.04), location: 0.25),
                        .init(color: Color.clear, location: 0.55),
                        .init(color: Color.white.opacity(isLight ? 0.14 : 0.05), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                if let pt = hoverPoint {
                    RadialGradient(
                        colors: [Color.white.opacity(isLight ? 0.28 : 0.14), Color.clear],
                        center: .center,
                        startRadius: 4,
                        endRadius: 115
                    )
                    .frame(width: 230, height: 230)
                    .position(pt)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .allowsHitTesting(false)
        }
    }

    /// Dual-layer Fresnel optical glass rim (bright clean specular highlight without muddy dark tint).
    private var crystalGlassBorderOverlay: some View {
        let radius: CGFloat = store.isDockedToEdge ? 7 : 20
        let isCrystal = (store.materialStyle == .crispGlass && !store.isDockedToEdge)
        let isLight = (colorScheme == .light)

        return ZStack {
            if isCrystal && !store.isDragTargeted {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        isLight ? Color.black.opacity(0.08) : Color.black.opacity(0.18),
                        lineWidth: 0.5
                    )
            }

            RoundedRectangle(cornerRadius: max(1, radius - 0.5), style: .continuous)
                .inset(by: isCrystal && !store.isDragTargeted ? 0.5 : 0)
                .strokeBorder(
                    store.isDragTargeted
                        ? AnyShapeStyle(Color.accentColor)
                        : AnyShapeStyle(
                            LinearGradient(
                                stops: isCrystal
                                    ? [
                                        .init(color: Color.white.opacity(isLight ? 0.88 : 0.58), location: 0.0),
                                        .init(color: Color.white.opacity(isLight ? 0.34 : 0.16), location: 0.48),
                                        .init(color: Color.white.opacity(isLight ? 0.65 : 0.34), location: 1.0)
                                    ]
                                    : [
                                        .init(color: Color.white.opacity(0.32), location: 0.0),
                                        .init(color: Color.white.opacity(0.08), location: 1.0)
                                    ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        ),
                    lineWidth: store.isDragTargeted ? 2.5 : (isCrystal ? 1.0 : 0.9)
                )
        }
        .animation(.easeInOut(duration: 0.14), value: store.isDragTargeted)
        .allowsHitTesting(false)
    }

    // MARK: - Docked Edge Breathing Tab

    private var dockedBreathingTab: some View {
        Button(action: onUndock) {
            VStack(spacing: 6) {
                Capsule()
                    .fill(store.isEmpty ? Color.primary.opacity(0.45) : Color.accentColor)
                    .frame(width: 4, height: 38)
                if store.totalItemCount > 0 {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 5, height: 5)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("悬停或点击展开 FileShelf")
    }

    private var isSystemGlass: Bool {
        store.materialStyle == .systemGlass
    }

    private var isCrystalGlass: Bool {
        store.materialStyle == .crispGlass
    }

    /// Adaptive high-legibility surface fill: bright white-frosted capsules in Light Mode
    /// (avoiding muddy gray overlays) and crisp translucent pills in Dark Mode.
    private func surfaceFill(normal: Double, hovered: Double = 0, isHovered: Bool = false) -> Color {
        if isSystemGlass {
            return Color(nsColor: .windowBackgroundColor).opacity(isHovered ? max(hovered, 0.68) : max(normal, 0.52))
        }
        if isCrystalGlass {
            return colorScheme == .light
                ? Color.white.opacity(isHovered ? 0.72 : 0.52)
                : Color.white.opacity(isHovered ? 0.18 : 0.11)
        }
        return Color.primary.opacity(isHovered ? hovered : normal)
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isSystemGlass ? Color.primary.opacity(0.85) : Color.secondary)
                Text("FileShelf")
                    .font(.system(size: 13, weight: .semibold))
                    .shadow(color: isSystemGlass ? Color(nsColor: .windowBackgroundColor).opacity(0.6) : .clear, radius: 3)
                if store.totalItemCount > 0 {
                    Text("\(store.totalItemCount)")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .background(Color.blue, in: Capsule())
                }
            }

            Spacer()

            HStack(spacing: 5) {
                headerCircleButton(
                    icon: store.isPinned ? "pin.fill" : "pin",
                    active: store.isPinned,
                    help: store.isPinned ? "已锁定常驻" : "锁定常驻（拖空不自动隐藏）"
                ) {
                    store.isPinned.toggle()
                }

                headerCircleButton(
                    icon: "sidebar.right",
                    active: false,
                    help: "停靠折叠到屏边",
                    action: onDockToEdge
                )

                Menu {
                    Button {
                        onCaptureScreenshot()
                    } label: {
                        Label("快捷截屏入架", systemImage: "camera.viewfinder")
                    }

                    Button {
                        onImportClipboard()
                    } label: {
                        Label("从剪贴板添加", systemImage: "doc.on.clipboard")
                    }

                    if !store.recentHistory.isEmpty {
                        Menu {
                            ForEach(store.recentHistory) { historyItem in
                                Button {
                                    store.restoreFromHistory(id: historyItem.id)
                                } label: {
                                    Text(historyItem.displayName)
                                }
                            }
                            Divider()
                            Button(role: .destructive) {
                                store.clearHistory()
                            } label: {
                                Label("清空历史记录", systemImage: "trash")
                            }
                        } label: {
                            Label("最近移除 / 恢复 (\(store.recentHistory.count))", systemImage: "clock.arrow.circlepath")
                        }
                    }

                    if !store.isEmpty {
                        Divider()
                        Button(role: .destructive) {
                            store.clearAll()
                        } label: {
                            Label("清空全部", systemImage: "trash")
                        }
                    }

                    Divider()

                    Button {
                        onOpenSettings()
                    } label: {
                        Label("偏好设置…", systemImage: "gearshape")
                    }

                    Button {
                        onCheckForUpdates()
                    } label: {
                        Label("检查更新…", systemImage: "arrow.triangle.2.circlepath")
                    }

                    Button {
                        onQuit()
                    } label: {
                        Label("退出 FileShelf", systemImage: "power")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(isSystemGlass ? Color.primary.opacity(0.85) : Color.secondary)
                        .frame(width: 23, height: 23)
                        .background(surfaceFill(normal: 0.09), in: Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("更多操作")

                headerCircleButton(
                    icon: "xmark",
                    active: false,
                    help: "隐藏 (Esc)",
                    action: onClose
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 2)
    }

    private func headerCircleButton(
        icon: String,
        active: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        HoverCircleButton(icon: icon, active: active, isSystemGlass: isSystemGlass, help: help, action: action)
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            VStack(spacing: 7) {
                Image(systemName: store.isDragTargeted ? "arrow.down.circle.fill" : "plus.square.dashed")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(store.isDragTargeted ? Color.accentColor : Color.primary.opacity(0.75))
                    .scaleEffect(store.isDragTargeted ? 1.1 : 1.0)
                    .animation(.easeOut(duration: 0.14), value: store.isDragTargeted)

                Text(store.isDragTargeted ? "松开暂存" : "拖入文件、图片或文本")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.80))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isSystemGlass ? Color(nsColor: .windowBackgroundColor).opacity(0.36) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        store.isDragTargeted ? Color.accentColor : Color.primary.opacity(isSystemGlass ? 0.24 : 0.16),
                        style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                    )
            )

            HStack(spacing: 8) {
                Button(action: onCaptureScreenshot) {
                    Label("截屏", systemImage: "camera.viewfinder")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(surfaceFill(normal: 0.11), in: Capsule())
                }
                .buttonStyle(SpringPressButtonStyle())

                Button(action: onImportClipboard) {
                    Label("剪贴板", systemImage: "doc.on.clipboard")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(surfaceFill(normal: 0.11), in: Capsule())
                }
                .buttonStyle(SpringPressButtonStyle())
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Left File List

    private var groupListView: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(store.groups) { group in
                    ShelfGroupRow(
                        group: group,
                        store: store,
                        onStartDrag: onStartDrag,
                        onQuickLook: onQuickLook,
                        onPinImage: onPinImage,
                        onAnnotateImage: onAnnotateImage
                    )
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .top).combined(with: .opacity),
                            removal: .scale(scale: 0.92).combined(with: .opacity)
                        )
                    )
                }
            }
            .padding(.vertical, 2)
            .animation(.spring(response: 0.28, dampingFraction: 0.84), value: store.groups)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Auto-Compacting Right Action Rail (Zero Empty Gaps!)

    private var rightActionRail: some View {
        let allItems = store.allItems
        let fileURLs = allItems.compactMap { !$0.isMissing ? $0.fileURL : nil }
        let hasFiles = !fileURLs.isEmpty
        let imageItems = allItems.filter { FileActions.isImageItem($0) }
        let hasImages = !imageItems.isEmpty
        let matchingActions = hasFiles ? store.customActions.filter { $0.matches(urls: fileURLs) } : []

        return VStack(spacing: 5) {
            if hasFiles {
                railButton(icon: "eye", label: "预览", help: "快速预览 (空格)") {
                    onQuickLook(allItems)
                }
            }

            if hasImages {
                railButton(icon: "text.viewfinder", label: "OCR", help: "识别图片文字（自动复制并入架）") {
                    FileActions.recognizeText(from: imageItems, store: store)
                }

                railButton(icon: "pin.square", label: "贴图", help: "钉在桌面悬浮对照（滚轮缩放）") {
                    if let url = imageItems.first?.fileURL {
                        onPinImage(url)
                    }
                }

                Menu {
                    if let firstImgURL = imageItems.first?.fileURL {
                        Button {
                            onAnnotateImage(firstImgURL)
                        } label: {
                            Label("标注图片（红框 / 箭头 / 马赛克）", systemImage: "pencil.tip.crop.circle")
                        }
                        Divider()
                    }
                    Button("转为 JPEG（压缩体积）") {
                        FileActions.processImages(items: imageItems, action: .convertToJPEG, store: store)
                    }
                    Button("转为 PNG") {
                        FileActions.processImages(items: imageItems, action: .convertToPNG, store: store)
                    }
                    Button("尺寸缩小 50%") {
                        FileActions.processImages(items: imageItems, action: .resizeHalf, store: store)
                    }
                    Button("清除 EXIF 隐私信息") {
                        FileActions.stripEXIF(items: imageItems, store: store)
                    }
                    if imageItems.count >= 2 {
                        Divider()
                        Button("多图合并为 PDF (\(imageItems.count) 张)") {
                            FileActions.mergeImagesToPDF(items: imageItems, store: store)
                        }
                        Button("多图纵向拼成长图 (\(imageItems.count) 张)") {
                            FileActions.stitchImagesVertically(items: imageItems, store: store)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(width: 14)
                        Text("图片")
                            .font(.system(size: 11, weight: .medium))
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                            .opacity(0.65)
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 9)
                    .frame(height: 27)
                    .frame(maxWidth: .infinity)
                    .background(surfaceFill(normal: 0.10), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .help("图片标注 / 转格式 / 去 EXIF / 拼图合 PDF")
            }

            if hasFiles {
                railButton(icon: "doc.zipper", label: "打包", help: "一键打包为 ZIP") {
                    FileActions.createZipArchive(items: allItems, store: store)
                }

                railButton(icon: "paperplane", label: "隔空", help: "通过 AirDrop 分享") {
                    FileActions.shareViaAirDrop(items: allItems)
                }

                if !matchingActions.isEmpty {
                    Menu {
                        ForEach(matchingActions) { action in
                            Button {
                                FileActions.runCustomAction(action, items: allItems, store: store)
                            } label: {
                                Label(
                                    action.name,
                                    systemImage: action.kind == .appleShortcut ? "square.stack.3d.up" : "terminal"
                                )
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 11, weight: .medium))
                                .frame(width: 14)
                            Text("动作")
                                .font(.system(size: 11, weight: .medium))
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .semibold))
                                .opacity(0.65)
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 9)
                        .frame(height: 27)
                        .frame(maxWidth: .infinity)
                        .background(surfaceFill(normal: 0.10), in: Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .help("运行自定义脚本 / 快捷指令")
                }
            }

            railButton(icon: "doc.on.clipboard", label: "复制", help: "复制全部到剪贴板") {
                FileActions.copyToClipboard(items: allItems)
            }

            railButton(icon: "trash", label: "清空", help: "清空全部", isDestructive: true) {
                store.clearAll()
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .frame(width: 86)
    }

    private func railButton(
        icon: String,
        label: String,
        help: String,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        HoverRailButton(
            icon: icon,
            label: label,
            help: help,
            isDestructive: isDestructive,
            isSystemGlass: isSystemGlass,
            action: action
        )
    }
}

private struct SpringPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .opacity(configuration.isPressed ? 0.82 : 1.0)
            .animation(.spring(response: 0.2, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

private struct HoverCircleButton: View {
    let icon: String
    let active: Bool
    let isSystemGlass: Bool
    let help: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(active ? Color.accentColor : (isHovered || isSystemGlass ? Color.primary : Color.secondary))
                .frame(width: 23, height: 23)
                .background(
                    active
                        ? Color.accentColor.opacity(isHovered ? 0.34 : 0.24)
                        : (isSystemGlass
                            ? Color(nsColor: .windowBackgroundColor).opacity(isHovered ? 0.74 : 0.54)
                            : Color.primary.opacity(isHovered ? 0.16 : 0.09)),
                    in: Circle()
                )
        }
        .buttonStyle(SpringPressButtonStyle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .help(help)
    }
}

private struct HoverRailButton: View {
    let icon: String
    let label: String
    let help: String
    let isDestructive: Bool
    let isSystemGlass: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(width: 14)
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(isDestructive ? Color.red.opacity(0.95) : Color.primary)
            .padding(.horizontal, 9)
            .frame(height: 27)
            .frame(maxWidth: .infinity)
            .background(
                isDestructive
                    ? (isSystemGlass
                        ? Color(nsColor: .windowBackgroundColor).opacity(isHovered ? 0.80 : 0.64)
                        : Color.red.opacity(isHovered ? 0.24 : 0.14))
                    : (isSystemGlass
                        ? Color(nsColor: .windowBackgroundColor).opacity(isHovered ? 0.76 : 0.58)
                        : Color.primary.opacity(isHovered ? 0.18 : 0.10)),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isDestructive && isSystemGlass ? Color.red.opacity(0.35) : Color.primary.opacity(isSystemGlass ? 0.10 : 0.0),
                        lineWidth: 0.75
                    )
            )
        }
        .buttonStyle(SpringPressButtonStyle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .help(help)
    }
}

// MARK: - Group Row

private struct ShelfGroupRow: View {
    let group: ShelfGroup
    @ObservedObject var store: ShelfStore
    let onStartDrag: (UUID, UUID?, NSEvent) -> Void
    let onQuickLook: ([ShelfItem]) -> Void
    let onPinImage: (URL) -> Void
    let onAnnotateImage: (URL) -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 5) {
            ZStack(alignment: .trailing) {
                HStack(spacing: 9) {
                    if group.isStack {
                        StackedThumbnailView(
                            images: group.items.prefix(3).map { store.thumbnail(for: $0) },
                            count: group.items.count,
                            size: 36
                        )
                    } else if let first = group.items.first {
                        Image(nsImage: store.thumbnail(for: first))
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 36, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
                            .opacity(first.isMissing ? 0.45 : 1.0)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.title)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(group.hasValidItems ? .primary : .secondary)

                        Text(group.subtitle)
                            .font(.system(size: 10.5))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(group.hasValidItems ? Color.secondary : Color.orange)
                    }

                    Spacer(minLength: group.isStack ? 68 : 48)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(
                            store.materialStyle == .systemGlass
                                ? Color(nsColor: .windowBackgroundColor).opacity(isHovered ? 0.76 : 0.58)
                                : Color.primary.opacity(isHovered ? 0.14 : 0.08)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            Color.primary.opacity(store.materialStyle == .systemGlass ? 0.10 : 0.0),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                )
                .overlay(
                    AppKitDragBridge(
                        isDraggable: group.hasValidItems,
                        onStartDrag: { event in
                            onStartDrag(group.id, nil, event)
                        }
                    )
                )

                HStack(spacing: 4) {
                    if group.isStack {
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                store.toggleExpanded(groupID: group.id)
                            }
                        } label: {
                            Image(systemName: group.isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 22)
                                .background(Color.primary.opacity(0.10), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help(group.isExpanded ? "收起明细" : "展开明细")
                    }

                    itemActionMenu(items: group.items, onRemove: {
                        store.removeGroup(id: group.id)
                    })

                    Button {
                        store.removeGroup(id: group.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .background(Color.primary.opacity(0.10), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("移除")
                }
                .padding(.trailing, 7)
            }
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.12)) {
                    isHovered = hovering
                }
            }

            if group.isExpanded && group.isStack {
                VStack(spacing: 4) {
                    ForEach(group.items) { item in
                        ExpandedSubItemRow(
                            item: item,
                            thumbnail: store.thumbnail(for: item),
                            onStartDrag: { event in
                                onStartDrag(group.id, item.id, event)
                            },
                            onQuickLook: {
                                onQuickLook([item])
                            },
                            onRemove: {
                                store.remove(itemID: item.id)
                            }
                        )
                    }
                }
                .padding(.leading, 12)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func itemActionMenu(items: [ShelfItem], onRemove: @escaping () -> Void) -> some View {
        let hasFiles = items.contains { !$0.isMissing && $0.fileURL != nil }
        let imageItems = items.filter { FileActions.isImageItem($0) }
        let hasImages = !imageItems.isEmpty

        return Menu {
            if hasFiles {
                Button {
                    onQuickLook(items)
                } label: {
                    Label("快速预览 (Quick Look)", systemImage: "eye")
                }

                if hasImages {
                    Button {
                        FileActions.recognizeText(from: imageItems, store: store)
                    } label: {
                        Label("OCR 识别文字", systemImage: "text.viewfinder")
                    }

                    if let firstImgURL = imageItems.first?.fileURL {
                        Button {
                            onAnnotateImage(firstImgURL)
                        } label: {
                            Label("标注图片…", systemImage: "pencil.tip.crop.circle")
                        }

                        Button {
                            onPinImage(firstImgURL)
                        } label: {
                            Label("钉在桌面悬浮贴图", systemImage: "pin.square")
                        }
                    }

                    Menu("图片处理") {
                        Button("转为 JPEG（压缩）") {
                            FileActions.processImages(items: imageItems, action: .convertToJPEG, store: store)
                        }
                        Button("转为 PNG") {
                            FileActions.processImages(items: imageItems, action: .convertToPNG, store: store)
                        }
                        Button("尺寸缩小 50%") {
                            FileActions.processImages(items: imageItems, action: .resizeHalf, store: store)
                        }
                        Button("清除 EXIF 隐私") {
                            FileActions.stripEXIF(items: imageItems, store: store)
                        }
                        if imageItems.count >= 2 {
                            Divider()
                            Button("合并为 PDF") {
                                FileActions.mergeImagesToPDF(items: imageItems, store: store)
                            }
                            Button("纵向拼成长图") {
                                FileActions.stitchImagesVertically(items: imageItems, store: store)
                            }
                        }
                    }
                }

                if items.count == 1, let single = items.first {
                    Button {
                        FileActions.promptRename(item: single, store: store)
                    } label: {
                        Label("重命名…", systemImage: "pencil")
                    }
                }

                Button {
                    FileActions.createZipArchive(items: items, store: store)
                } label: {
                    Label("压缩为 ZIP", systemImage: "doc.zipper")
                }

                Button {
                    FileActions.shareViaAirDrop(items: items)
                } label: {
                    Label("AirDrop 分享", systemImage: "paperplane")
                }

                let rowURLs = items.compactMap { !$0.isMissing ? $0.fileURL : nil }
                let rowActions = store.customActions.filter { $0.matches(urls: rowURLs) }
                if !rowActions.isEmpty {
                    Menu("自定义动作") {
                        ForEach(rowActions) { action in
                            Button(action.name) {
                                FileActions.runCustomAction(action, items: items, store: store)
                            }
                        }
                    }
                }

                Divider()

                Button {
                    FileActions.revealInFinder(items: items)
                } label: {
                    Label("在访达中显示", systemImage: "folder")
                }

                Button {
                    FileActions.copyPaths(items: items)
                } label: {
                    Label("复制路径", systemImage: "link")
                }
            }

            Button {
                FileActions.copyToClipboard(items: items)
            } label: {
                Label("复制到剪贴板", systemImage: "doc.on.clipboard")
            }

            Divider()

            Button(role: .destructive, action: onRemove) {
                Label("从架子移除", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(Color.primary.opacity(0.10), in: Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("对此项执行操作")
    }
}

private struct ExpandedSubItemRow: View {
    let item: ShelfItem
    let thumbnail: NSImage
    let onStartDrag: (NSEvent) -> Void
    let onQuickLook: () -> Void
    let onRemove: () -> Void

    @State private var isHovered = false

    var body: some View {
        ZStack(alignment: .trailing) {
            HStack(spacing: 8) {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .opacity(item.isMissing ? 0.45 : 1.0)

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.displayName)
                        .font(.system(size: 11.5, weight: .regular))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(item.isMissing ? .secondary : .primary)

                    if item.isMissing {
                        Text(item.subtitle)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.orange)
                    }
                }

                Spacer(minLength: 42)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(isHovered ? 0.12 : 0.06))
            )
            .overlay(
                AppKitDragBridge(
                    isDraggable: !item.isMissing,
                    onStartDrag: onStartDrag
                )
            )

            HStack(spacing: 3) {
                if !item.isMissing && item.fileURL != nil {
                    Button(action: onQuickLook) {
                        Image(systemName: "eye")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help("快速预览")
                }

                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("移除")
            }
            .padding(.trailing, 5)
        }
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - Stacked Thumbnail Visual

private struct StackedThumbnailView: View {
    let images: [NSImage]
    let count: Int
    let size: CGFloat

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ZStack {
                ForEach(Array(images.enumerated().reversed()), id: \.offset) { index, img in
                    let angle = index == 0 ? 0.0 : (index == 1 ? -7.0 : 7.0)
                    let offsetX = index == 0 ? 0.0 : (index == 1 ? -4.0 : 4.0)
                    let offsetY = CGFloat(index) * -1.5

                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: size * 0.84, height: size * 0.84)
                        .padding(size * 0.06)
                        .background(
                            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.90))
                                .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
                        )
                        .rotationEffect(.degrees(angle))
                        .offset(x: offsetX, y: offsetY)
                }
            }
            .frame(width: size + 6, height: size + 4)

            Text("\(count)")
                .font(.system(size: max(9.5, size * 0.24), weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 4.5)
                .padding(.vertical, 1)
                .background(Color.accentColor, in: Capsule())
                .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
                .offset(x: 4, y: -3)
        }
    }
}

private struct AlwaysActiveMaterialModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.materialActiveAppearance(.active)
        } else {
            content
        }
    }
}

// MARK: - AppKit Drag Bridge (Zero Gesture Conflict)

private struct AppKitDragBridge: NSViewRepresentable {
    let isDraggable: Bool
    let onStartDrag: (NSEvent) -> Void

    func makeNSView(context: Context) -> DragCatcherView {
        let view = DragCatcherView()
        view.isDraggable = isDraggable
        view.onStartDrag = onStartDrag
        return view
    }

    func updateNSView(_ nsView: DragCatcherView, context: Context) {
        nsView.isDraggable = isDraggable
        nsView.onStartDrag = onStartDrag
    }
}

@MainActor
private final class DragCatcherView: NSView {
    var isDraggable: Bool = true
    var onStartDrag: ((NSEvent) -> Void)?

    private var mouseDownEvent: NSEvent?
    private var didStartDrag = false
    private let dragThreshold: CGFloat = 4.0

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDraggable, !didStartDrag, let startEvent = mouseDownEvent else { return }
        let dx = event.locationInWindow.x - startEvent.locationInWindow.x
        let dy = event.locationInWindow.y - startEvent.locationInWindow.y
        if hypot(dx, dy) >= dragThreshold {
            didStartDrag = true
            onStartDrag?(startEvent)
        }
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownEvent = nil
        didStartDrag = false
    }
}
