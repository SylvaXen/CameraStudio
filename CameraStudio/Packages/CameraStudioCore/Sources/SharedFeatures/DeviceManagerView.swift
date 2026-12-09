import SwiftUI
import SharedContracts

extension CameraState {
    var title: String {
        switch self {
        case .disconnected: "未连接"
        case .connecting: "正在连接"
        case .connected: "已连接"
        case .disconnecting: "正在断开"
        case .failed: "连接失败"
        }
    }
}

struct DeviceManagerView: View {
    @Environment(\.studioLanguage) private var l
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: WorkbenchModel
    @State private var changingConnection = false
    @State private var showsCameraCard = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(l.text("设备管理"), systemImage: "camera").font(.headline)
                Spacer()
                Button(l.text("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.cameraName ?? l.text("Nikon USB 相机")).fontWeight(.semibold)
                    Text(l.text(model.cameraState == .connecting && model.cameraName == nil ? "正在搜索 Nikon 相机" : model.cameraState.title))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if changingConnection { ProgressView().controlSize(.small) }
                Button(l.text(connectionAction)) {
                    changingConnection = true
                    Task {
                        defer { changingConnection = false }
                        if model.cameraState == .connected || model.cameraState == .connecting { await model.disconnect() }
                        else { await model.connect() }
                    }
                }.disabled((changingConnection && model.cameraState != .connecting) || model.cameraState == .disconnecting)
            }
            if model.cameraState != .connected {
                Text(l.text("使用 USB 数据线连接并打开相机。如有 USB 模式设置，请选择 MTP/PTP。"))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if !model.cameraCatalogReady {
                Label(l.text("正在读取存储卡目录"), systemImage: "sdcard")
                    .foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { cardActions }
                VStack(alignment: .leading, spacing: 8) { cardActions }
            }
            .disabled(!model.canBrowseCameraCard)
            Toggle(l.text("跟随最新照片"), isOn: $model.followsLatest)
            Divider()
            HStack {
                Text(l.text("照片传输")).fontWeight(.medium)
                Spacer()
                Button(l.text("重试失败传输")) { Task { await model.retry() } }
                    .disabled(!model.canBrowseCameraCard || !model.transfers.contains { $0.state == .failed })
            }
            if model.transfers.isEmpty {
                Text(l.text("暂无传输记录")).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 9) {
                        ForEach(model.transfers.reversed()) { transfer in
                            VStack(alignment: .leading, spacing: 2) {
                                LabeledContent(transfer.file.name, value: l.text(transferTitle(transfer.state)))
                                    .lineLimit(1)
                                if let error = transfer.error { Text(l.message(error)).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }.frame(height: 135)
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(width: 435)
        #endif
        .sheet(isPresented: $showsCameraCard) { CameraCardView(model: model) }
        .alert(l.text("操作未完成"), isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button(l.text("好")) { model.errorMessage = nil }
        } message: { Text(l.message(model.errorMessage ?? "")) }
    }

    @ViewBuilder private var cardActions: some View {
        Button(l.text("浏览相机照片"), systemImage: "photo.on.rectangle") { showsCameraCard = true }
            .buttonStyle(.borderedProminent)
        Button(l.text("导入卡上最新照片"), systemImage: "arrow.down.to.line") { Task { await model.importLatestCameraPhoto() } }
    }

    private var connectionAction: String {
        switch model.cameraState {
        case .connecting: "取消连接"
        case .connected, .disconnecting: "断开连接"
        case .disconnected, .failed: "连接"
        }
    }

    private func transferTitle(_ state: TransferState) -> String {
        switch state {
        case .pending: "等待传输"
        case .downloading: "正在传输"
        case .completed: "完成"
        case .failed: "传输失败"
        }
    }
}
