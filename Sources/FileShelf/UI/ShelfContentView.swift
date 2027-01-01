import AppKit
import SwiftUI

struct ShelfContentView: View {
    @ObservedObject var store: ShelfStore
    let onStartDrag: (UUID, UUID?, NSEvent) -> Void
    let onQuickLook: ([ShelfItem]) -> Void
    let onCaptureScreenshot: () -> Void
    let onImportClipboard: () -> Void
    let onOpenSettings: () -> Void
    let onClose: () -> Void
    let onQuit: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            minimalHeader

            if store.isEmpty {
                emptyStateView
            } else {
                Divider()
                    .opacity(0.22)

                HStack(spacing: 0) {
                    groupListView

                    Divider()
                        .opacity(0.22)

                    rightActionRail
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(
                    store.isDragTargeted ? Color.accentColor : Color.clear,
                    lineWidth: store.isDragTargeted ? 2.5 : 0
                )
                .animation(.easeInOut(duration: 0.14), value: store.isDragTargeted)
                .allowsHitTesting(false)
        )
    }

    // MARK: - Minimal Top Bar

    private var minimalHeader: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("FileShelf")
                    .font(.system(size: 12.5, weight: .semibold))
                if store.totalItemCount > 0 {
                    Text("\(store.totalItemCount)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.22), in: Capsule())
                }
            }

            Spacer()

            Button {
                store.isPinned.toggle()
            } label: {
                Image(systemName: store.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(store.isPinned ? Color.accentColor : Color.secondary)
                    .frame(width: 22, height: 22)
                    .background(
                        store.isPinned ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.08),
                        in: Circle()
                    )
            }
            .buttonStyle(.plain)
            .help(store.isPinned ? "已锁定常驻（点击取消）" : "锁定常驻（拖空不自动隐藏）")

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
                    onQuit()
                } label: {
                    Label("退出 FileShelf", systemImage: "power")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多操作")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .help("隐藏 (Esc)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 4)

            Image(systemName: store.isDragTargeted ? "arrow.down.circle.fill" : "plus.square.dashed")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(store.isDragTargeted ? Color.accentColor : Color.secondary)
                .scaleEffect(store.isDragTargeted ? 1.1 : 1.0)
                .animation(.easeOut(duration: 0.14), value: store.isDragTargeted)

            Text(store.isDragTargeted ? "松开暂存" : "拖入文件、图片或文本")
                .font(.system(size: 12.5, weight: .medium))

            Spacer(minLength: 4)

            HStack(spacing: 8) {
                Button(action: onCaptureScreenshot) {
                    Label("截屏", systemImage: "camera.viewfinder")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)

                Button(action: onImportClipboard) {
                    Label("剪贴板", systemImage: "doc.on.clipboard")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Left File List (Always Visible When Non-Empty)

    private var groupListView: some View {
        ScrollView {
            LazyVStack(spacing: 7) {
                ForEach(store.groups) { group in
                    ShelfGroupRow(
                        group: group,
                        store: store,
                        onStartDrag: onStartDrag,
                        onQuickLook: onQuickLook
                    )
                }
            }
            .padding(10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Right-Side Dropover-Style Action Rail

    private var rightActionRail: some View {
        let allItems = store.allItems
        let hasFiles = allItems.contains { !$0.isMissing && $0.fileURL != nil }
        let hasImages = allItems.contains { FileActions.isImageItem($0) }

        return VStack(spacing: 6) {
            railButton(
                icon: "eye",
                help: "快速预览 (空格)",
                enabled: hasFiles
            ) {
                onQuickLook(allItems)
            }

            railButton(
                icon: "doc.zipper",
                help: "一键打包为 ZIP",
                enabled: hasFiles
            ) {
                FileActions.createZipArchive(items: allItems, store: store)
            }

            railButton(
                icon: "paperplane",
                help: "通过 AirDrop 分享",
                enabled: hasFiles
            ) {
                FileActions.shareViaAirDrop(items: allItems)
            }

            Menu {
                Button("转为 JPEG（压缩体积）") {
                    FileActions.processImages(items: allItems, action: .convertToJPEG, store: store)
                }
                Button("转为 PNG") {
                    FileActions.processImages(items: allItems, action: .convertToPNG, store: store)
                }
                Button("尺寸缩小 50%") {
                    FileActions.processImages(items: allItems, action: .resizeHalf, store: store)
                }
            } label: {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(hasImages ? .primary : .tertiary)
                    .frame(width: 30, height: 30)
                    .background(Color.primary.opacity(hasImages ? 0.08 : 0.03), in: RoundedRectangle(cornerRadius: 8))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(!hasImages)
            .help("图片转格式 / 压缩缩放")

            railButton(
                icon: "doc.on.clipboard",
                help: "复制全部到剪贴板",
                enabled: !allItems.isEmpty
            ) {
                FileActions.copyToClipboard(items: allItems)
            }

            railButton(
                icon: "camera.viewfinder",
                help: "快捷截屏入架",
                enabled: true
            ) {
                onCaptureScreenshot()
            }

            Spacer(minLength: 4)

            railButton(
                icon: "trash",
                help: "清空全部",
                enabled: !allItems.isEmpty,
                isDestructive: true
            ) {
                store.clearAll()
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .frame(width: 44)
    }

    private func railButton(
        icon: String,
        help: String,
        enabled: Bool,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(
                    !enabled
                        ? Color.secondary.opacity(0.35)
                        : (isDestructive ? Color.red.opacity(0.85) : Color.primary)
                )
                .frame(width: 30, height: 30)
                .background(
                    Color.primary.opacity(enabled ? 0.08 : 0.03),
                    in: RoundedRectangle(cornerRadius: 8)
                )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
    }
}

// MARK: - Group Row (Independent Drop Batch + Per-Item Actions)

private struct ShelfGroupRow: View {
    let group: ShelfGroup
    @ObservedObject var store: ShelfStore
    let onStartDrag: (UUID, UUID?, NSEvent) -> Void
    let onQuickLook: ([ShelfItem]) -> Void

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
                            .clipShape(RoundedRectangle(cornerRadius: 7))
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
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 11)
                        .fill(Color.primary.opacity(isHovered ? 0.11 : 0.065))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                )
                .overlay(
                    AppKitDragBridge(
                        isDraggable: group.hasValidItems,
                        onStartDrag: { event in
                            onStartDrag(group.id, nil, event)
                        }
                    )
                )

                // Per-row quick controls (always easy to tap on touchscreen too)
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
                                .frame(width: 21, height: 21)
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
                            .frame(width: 20, height: 20)
                            .background(Color.primary.opacity(0.07), in: Circle())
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
                            store: store,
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
        let hasImages = items.contains { FileActions.isImageItem($0) }

        return Menu {
            if hasFiles {
                Button {
                    onQuickLook(items)
                } label: {
                    Label("快速预览 (Quick Look)", systemImage: "eye")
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

                if hasImages {
                    Menu("图片处理") {
                        Button("转为 JPEG（压缩）") {
                            FileActions.processImages(items: items, action: .convertToJPEG, store: store)
                        }
                        Button("转为 PNG") {
                            FileActions.processImages(items: items, action: .convertToPNG, store: store)
                        }
                        Button("尺寸缩小 50%") {
                            FileActions.processImages(items: items, action: .resizeHalf, store: store)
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
                .frame(width: 21, height: 21)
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
    @ObservedObject var store: ShelfStore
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
                    .clipShape(RoundedRectangle(cornerRadius: 5))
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
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.primary.opacity(isHovered ? 0.09 : 0.045))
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
                            RoundedRectangle(cornerRadius: size * 0.18)
                                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.85))
                                .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: size * 0.18)
                                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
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
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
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
