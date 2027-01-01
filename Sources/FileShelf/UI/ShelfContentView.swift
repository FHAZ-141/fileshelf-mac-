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

    private var usesModularClearGlass: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            return store.materialStyle == .clearGlass
        }
        #endif
        return false
    }

    var body: some View {
        Group {
            if store.isDockedToEdge {
                dockedBreathingTab
            } else if store.isEmpty {
                VStack(spacing: 8) {
                    liquidHeader
                    emptyStateView
                }
                .modifier(ClearGlassCardModifier(enabled: usesModularClearGlass, cornerRadius: 24))
                .padding(usesModularClearGlass ? 6 : 0)
            } else {
                HStack(spacing: 10) {
                    VStack(spacing: 6) {
                        liquidHeader
                        groupListIsland
                    }
                    .modifier(ClearGlassCardModifier(enabled: usesModularClearGlass, cornerRadius: 22))

                    rightActionIsland
                }
                .padding(usesModularClearGlass ? 6 : 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(
            RoundedRectangle(
                cornerRadius: store.isDockedToEdge ? 7 : 24,
                style: .continuous
            )
            .strokeBorder(
                store.isDragTargeted ? Color.accentColor : Color.clear,
                lineWidth: store.isDragTargeted ? 2.5 : 0
            )
            .animation(.easeInOut(duration: 0.14), value: store.isDragTargeted)
            .allowsHitTesting(false)
        )
    }

    // MARK: - Docked Edge Breathing Tab

    private var dockedBreathingTab: some View {
        Button(action: onUndock) {
            VStack(spacing: 6) {
                Capsule()
                    .fill(store.isEmpty ? Color.primary.opacity(0.42) : Color.accentColor)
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

    // MARK: - Liquid Glass Header (Zero Dividers, Concentric Pills)

    private var liquidHeader: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("FileShelf")
                    .font(.system(size: 13, weight: .semibold))
                if store.totalItemCount > 0 {
                    Text("\(store.totalItemCount)")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .background(Color.accentColor.opacity(0.88), in: Capsule())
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
                    help: "停靠折叠到屏边（拖到屏边也会自动吸附）",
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
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.08), in: Circle())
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
        .padding(.top, 12)
        .padding(.bottom, 2)
    }

    private func headerCircleButton(
        icon: String,
        active: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                .frame(width: 24, height: 24)
                .background(
                    active ? Color.accentColor.opacity(0.20) : Color.primary.opacity(0.08),
                    in: Circle()
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Empty State (Concentric Glass Drop Zone)

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            VStack(spacing: 8) {
                Image(systemName: store.isDragTargeted ? "arrow.down.circle.fill" : "plus.square.dashed")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(store.isDragTargeted ? Color.accentColor : Color.primary.opacity(0.75))
                    .scaleEffect(store.isDragTargeted ? 1.1 : 1.0)
                    .animation(.easeOut(duration: 0.14), value: store.isDragTargeted)

                Text(store.isDragTargeted ? "松开暂存" : "拖入文件、图片或文本")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.82))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        store.isDragTargeted ? Color.accentColor.opacity(0.85) : Color.white.opacity(0.22),
                        style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                    )
            )

            HStack(spacing: 8) {
                Button(action: onCaptureScreenshot) {
                    Label("截屏", systemImage: "camera.viewfinder")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.10), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.5))
                }
                .buttonStyle(.plain)

                Button(action: onImportClipboard) {
                    Label("剪贴板", systemImage: "doc.on.clipboard")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.10), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Left File List (Crystal-Clear Over Native Liquid Glass)

    private var groupListIsland: some View {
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
                }
            }
            .padding(4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Right Action Floating Island (Concentric Pills)

    private var rightActionIsland: some View {
        let allItems = store.allItems
        let hasFiles = allItems.contains { !$0.isMissing && $0.fileURL != nil }
        let imageItems = allItems.filter { FileActions.isImageItem($0) }
        let hasImages = !imageItems.isEmpty

        return VStack(spacing: 5) {
            railButton(icon: "eye", label: "预览", help: "快速预览 (空格)", enabled: hasFiles) {
                onQuickLook(allItems)
            }

            railButton(icon: "text.viewfinder", label: "OCR", help: "识别图片文字（自动复制并入架）", enabled: hasImages) {
                FileActions.recognizeText(from: imageItems, store: store)
            }

            railButton(icon: "pin.square", label: "贴图", help: "钉在桌面悬浮对照（滚轮缩放）", enabled: hasImages) {
                if let url = imageItems.first?.fileURL {
                    onPinImage(url)
                }
            }

            Spacer()
                .frame(height: 3)

            railButton(icon: "doc.zipper", label: "打包", help: "一键打包为 ZIP", enabled: hasFiles) {
                FileActions.createZipArchive(items: allItems, store: store)
            }

            railButton(icon: "paperplane", label: "隔空", help: "通过 AirDrop 分享", enabled: hasFiles) {
                FileActions.shareViaAirDrop(items: allItems)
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
                        .opacity(0.6)
                }
                .foregroundStyle(hasImages ? .primary : .tertiary)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .frame(maxWidth: .infinity)
                .modifier(ClearGlassCapsuleModifier(enabled: usesModularClearGlass, active: hasImages))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .disabled(!hasImages)
            .help("图片标注 / 转格式 / 去 EXIF / 拼图合 PDF")

            Spacer(minLength: 2)

            railButton(icon: "doc.on.clipboard", label: "复制", help: "复制全部到剪贴板", enabled: !allItems.isEmpty) {
                FileActions.copyToClipboard(items: allItems)
            }

            railButton(icon: "trash", label: "清空", help: "清空全部", enabled: !allItems.isEmpty, isDestructive: true) {
                store.clearAll()
            }
        }
        .padding(.vertical, usesModularClearGlass ? 2 : 4)
        .frame(width: 90)
    }

    private func railButton(
        icon: String,
        label: String,
        help: String,
        enabled: Bool,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(width: 14)
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(
                !enabled
                    ? Color.secondary.opacity(0.32)
                    : (isDestructive ? Color.red.opacity(0.92) : Color.primary)
            )
            .padding(.horizontal, 10)
            .frame(height: 32)
            .frame(maxWidth: .infinity)
            .modifier(ClearGlassCapsuleModifier(enabled: usesModularClearGlass, active: enabled))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
    }
}

// MARK: - Group Row (Concentric Floating Card)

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
                            .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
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
                        .fill(Color.primary.opacity(isHovered ? 0.11 : 0.055))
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
                                .background(Color.primary.opacity(0.08), in: Circle())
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
                            .background(Color.primary.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("移除")
                }
                .padding(.trailing, 7)
            }
            .onHover { hovering in
                isHovered = hovering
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
                .background(Color.primary.opacity(0.08), in: Circle())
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
                    .fill(Color.primary.opacity(isHovered ? 0.09 : 0.04))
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
                                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.88))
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

// MARK: - Native SwiftUI Liquid Glass Modifiers (Control Center Style)

private struct ClearGlassCardModifier: ViewModifier {
    let enabled: Bool
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if enabled, #available(macOS 26.0, *) {
            content
                .glassEffect(.clear, in: .rect(cornerRadius: cornerRadius))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private struct ClearGlassCapsuleModifier: ViewModifier {
    let enabled: Bool
    let active: Bool

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if enabled, #available(macOS 26.0, *) {
            content
                .glassEffect(active ? .clear.interactive() : .clear, in: .capsule)
        } else {
            content
                .background(
                    Color.primary.opacity(active ? 0.08 : 0.03),
                    in: Capsule()
                )
        }
        #else
        content
            .background(
                Color.primary.opacity(active ? 0.08 : 0.03),
                in: Capsule()
            )
        #endif
    }
}
