import ImageIO
import SharedContracts
import SwiftUI

struct CameraCardView: View {
    @Environment(\.studioLanguage) private var l
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let model: WorkbenchModel

    private enum Filter: String, CaseIterable {
        case all = "全部照片", raw = "RAW", jpeg = "JPEG"

        func includes(_ name: String) -> Bool {
            let suffix = (name as NSString).pathExtension.lowercased()
            switch self {
            case .all: return true
            case .raw: return suffix == "nef" || suffix == "nrw"
            case .jpeg: return suffix == "jpg" || suffix == "jpeg"
            }
        }
    }

    @State private var catalog: CameraCardCatalog?
    @State private var filter = Filter.all
    @State private var query = ""
    @State private var selectedIDs: Set<String> = []
    @State private var pendingDeletion: CameraCardSelection?
    @State private var isBusy = false
    @State private var loadError: String?
    @State private var operationError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(l.text("相机照片"), systemImage: "sdcard").font(.headline)
                Spacer()
                Button(l.text("完成")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isBusy)
            }.padding(16)
            Divider()
            HStack(spacing: 12) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(l.text("搜索文件名"), text: $query).textFieldStyle(.plain)
                }
                .padding(8)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                Picker(l.text("文件格式"), selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { option in
                        Text(l.text(option.rawValue)).tag(option)
                    }
                }.labelsHidden()
            }.padding(12)
            Divider()
            catalogContents.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            actionBar.padding(12)
        }
        .background(StudioPalette(scheme: scheme).panel)
        #if os(macOS)
        .frame(minWidth: 580, idealWidth: 680, minHeight: 420, idealHeight: 545)
        #endif
        .interactiveDismissDisabled(isBusy)
        .task(id: model.cameraCardRevision) { await reload() }
        .onChange(of: filter) { restrictSelectionToVisiblePhotos() }
        .onChange(of: query) { restrictSelectionToVisiblePhotos() }
        .confirmationDialog(l.text("从相机永久删除所选照片？"), isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), titleVisibility: .visible, presenting: pendingDeletion) { selection in
            Button(l.text("永久删除"), role: .destructive) {
                perform { try await model.deleteCameraCardPhotos(selection) }
            }
            Button(l.text("取消"), role: .cancel) { }
        } message: { selection in
            Text(l.format("已选 %@ 张", selection.photoIDs.count.formatted(.number.locale(l.locale))))
        }
        .alert(l.text("操作未完成"), isPresented: Binding(
            get: { operationError != nil },
            set: { if !$0 { operationError = nil } }
        )) {
            Button(l.text("好")) { operationError = nil }
        } message: { Text(l.message(operationError ?? "")) }
    }

    @ViewBuilder private var catalogContents: some View {
        if !model.canBrowseCameraCard {
            ContentUnavailableView(l.text(model.cameraState == .connected ? "正在读取存储卡目录" : "未连接"),
                                   systemImage: "sdcard")
        } else if let loadError {
            ContentUnavailableView(l.message(loadError), systemImage: "sdcard")
        } else if let catalog {
            let photos = visiblePhotos
            if photos.isEmpty {
                ContentUnavailableView(l.text(catalog.photos.isEmpty ? "存储卡上没有照片" : "没有匹配的照片"),
                                       systemImage: "photo.on.rectangle")
            } else {
                let transfers = transferStates
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 12)], spacing: 12) {
                        ForEach(photos) { photo in
                            Button { toggleSelection(photo.id) } label: {
                                CameraCardCell(photo: photo, isSelected: selectedIDs.contains(photo.id),
                                               transfer: transfers[photo.id]) {
                                    try await model.cameraCardThumbnail(id: photo.id, sessionID: catalog.sessionID)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selectedIDs.contains(photo.id) ? .isSelected : [])
                        }
                    }.padding(12)
                }.id(catalog.sessionID)
            }
        } else {
            ProgressView()
        }
    }

    private var actionBar: some View {
        let transfers = transferStates
        let selectedPhotos = catalog?.photos.filter { selectedIDs.contains($0.id) } ?? []
        let deletionAllowed = catalog?.allowsDeletion == true && selectedPhotos.allSatisfy {
            !$0.isProtected && transfers[$0.id] != .downloading && transfers[$0.id] != .pending
        }
        let importIDs = selectedIDs.filter { transfers[$0] == nil }
        return HStack {
            Text(l.format("已选 %@ 张", selectedIDs.count.formatted(.number.locale(l.locale))))
                .foregroundStyle(.secondary)
            Spacer()
            if isBusy { ProgressView().controlSize(.small) }
            Button(l.text("删除"), systemImage: "trash", role: .destructive) {
                if let sessionID = catalog?.sessionID {
                    // 确认时使用原来的选择，避免刷新目录或重连后改删其他照片。
                    pendingDeletion = CameraCardSelection(sessionID: sessionID, photoIDs: selectedIDs)
                }
            }
            .disabled(selectedIDs.isEmpty || !deletionAllowed)
            Button(l.text("导入所选"), systemImage: "arrow.down.to.line") {
                if let sessionID = catalog?.sessionID {
                    let selection = CameraCardSelection(sessionID: sessionID, photoIDs: importIDs)
                    perform { try await model.importCameraCardPhotos(selection) }
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(importIDs.isEmpty)
        }
        .disabled(isBusy || !model.canBrowseCameraCard)
    }

    private var transferStates: [String: TransferState] {
        Dictionary(uniqueKeysWithValues: model.transfers.map { ($0.file.id, $0.state) })
    }

    private var visiblePhotos: [CameraCardPhoto] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (catalog?.photos ?? []).filter {
            filter.includes($0.file.name) && (keyword.isEmpty || $0.file.name.localizedStandardContains(keyword))
        }
    }

    private func toggleSelection(_ id: String) {
        if selectedIDs.remove(id) == nil { selectedIDs.insert(id) }
    }

    private func restrictSelectionToVisiblePhotos() {
        selectedIDs.formIntersection(visiblePhotos.map(\.id))
    }

    private func reload() async {
        loadError = nil
        guard model.canBrowseCameraCard else {
            catalog = nil
            selectedIDs.removeAll()
            return
        }
        do {
            let updated = try await model.cameraCardPhotos()
            try Task.checkCancellation()
            if catalog?.sessionID != updated.sessionID { selectedIDs.removeAll() }
            catalog = updated
            restrictSelectionToVisiblePhotos()
        } catch {
            guard !Task.isCancelled else { return }
            catalog = nil
            selectedIDs.removeAll()
            loadError = error.localizedDescription
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do { try await operation() }
            catch { operationError = error.localizedDescription }
        }
    }
}

private struct CameraCardCell: View {
    @Environment(\.studioLanguage) private var l
    let photo: CameraCardPhoto
    let isSelected: Bool
    let transfer: TransferState?
    let loadThumbnail: @MainActor () async throws -> Data?
    @State private var thumbnail: CGImage?
    @State private var loadedThumbnail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.primary.opacity(0.08)
                .aspectRatio(1.5, contentMode: .fit)
                .overlay {
                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 1).resizable().scaledToFit()
                    } else {
                        Image(systemName: "photo").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
                            .padding(6).accessibilityHidden(true)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))
            HStack(spacing: 4) {
                Text(photo.file.name).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if photo.isProtected {
                    Image(systemName: "lock").help(l.text("受保护的照片")).accessibilityLabel(l.text("受保护的照片"))
                }
                if let transfer {
                    let info = transferIndicator(transfer)
                    Image(systemName: info.icon).help(l.text(info.title)).accessibilityLabel(l.text(info.title))
                }
            }
            .font(.caption)
            HStack(spacing: 4) {
                if let date = photo.date { Text(date.formatted(.dateTime.year().month().day().locale(l.locale))) }
                Spacer(minLength: 0)
                if photo.byteCount > 0 { Text(photo.byteCount.formatted(.byteCount(style: .file).locale(l.locale))) }
            }
            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(6)
        .background(Color.primary.opacity(isSelected ? 0.14 : 0.04), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isSelected ? Color.accentColor : .clear))
        .contentShape(Rectangle())
        .task {
            // 只为进入网格视口的项目向相机请求缩略图，避免先下载原片。
            guard !loadedThumbnail else { return }
            do {
                if let data = try await loadThumbnail(),
                   let source = CGImageSourceCreateWithData(data as CFData, nil) {
                    thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 320
                    ] as CFDictionary)
                }
                loadedThumbnail = true
            } catch {
                // 快速滚动取消的请求可在下次进入视口时重新加载。
                if !Task.isCancelled { loadedThumbnail = true }
            }
        }
    }

    private func transferIndicator(_ state: TransferState) -> (icon: String, title: String) {
        switch state {
        case .pending: ("clock", "等待传输")
        case .downloading: ("arrow.down.circle", "正在传输")
        case .completed: ("checkmark.circle", "已导入")
        case .failed: ("exclamationmark.circle", "传输失败")
        }
    }
}
