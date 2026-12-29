import Foundation
import AVFoundation
import MeriCore

/// 离线导出管理器（U-04 / M4-4）：AVAssetExportSession 将 HLS/视频合并导出为本地 MP4。
/// 仅用于用户合法授权内容；导出文件留在沙箱 Caches，需经「共享文件」另存。
@MainActor
final class MediaExportManager: ObservableObject {
    @Published private(set) var items: [DownloadItem] = []
    private let store: JSONFileStore
    private var sessions: [UUID: AVAssetExportSession] = [:]
    private var timers: [UUID: Timer] = [:]

    init(store: JSONFileStore) {
        self.store = store
        if let saved = store.load([DownloadItem].self, from: "downloads.json") {
            // 上次运行中断时的进行中任务无法恢复会话，明确标为失败，避免永远卡在导出中
            items = saved.map { item in
                var copy = item
                if copy.state == .exporting || copy.state == .waiting {
                    copy.state = .failed
                    copy.errorText = "App 重启导致导出中断，请重新添加"
                }
                return copy
            }
        }
    }

    private func persist() {
        store.save(items, to: "downloads.json")
    }

    private func outputDir() -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("exports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func add(url: URL, title: String? = nil) {
        let fallback = url.deletingPathExtension().lastPathComponent
        let item = DownloadItem(title: title?.isEmpty == false ? title! : (fallback.isEmpty ? "离线导出" : fallback),
                                sourceURL: url)
        items.insert(item, at: 0)
        persist()
        start(item)
    }

    func start(_ item: DownloadItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].state = .exporting
        items[index].progress = 0
        items[index].errorText = nil
        persist()

        let asset = AVURLAsset(url: item.sourceURL)
        guard let session = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetHighestQuality
        ) ?? AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetMediumQuality) else {
            fail(item.id, reason: "该地址不支持系统离线导出（可能受 DRM 或编码限制）")
            return
        }
        let destination = outputDir().appendingPathComponent("\(item.id.uuidString).mp4")
        try? FileManager.default.removeItem(at: destination)
        session.outputURL = destination
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        sessions[item.id] = session

        let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll(item.id) }
        }
        timers[item.id] = timer

        let taskID = item.id
        session.exportAsynchronously {
            Task { @MainActor in
                self.finish(taskID)
            }
        }
    }

    private func poll(_ id: UUID) {
        guard let session = sessions[id], let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].progress = Double(session.progress)
        if session.status == .completed || session.status == .failed || session.status == .cancelled {
            finish(id)
        }
    }

    private func finish(_ id: UUID) {
        timers[id]?.invalidate()
        timers.removeValue(forKey: id)
        let session = sessions.removeValue(forKey: id)
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        switch session?.status {
        case .completed:
            items[index].state = .completed
            items[index].progress = 1
            items[index].destinationURL = session?.outputURL
            if let url = session?.outputURL {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                items[index].fileSize = Int64(size)
            }
            items[index].errorText = nil
        case .cancelled:
            items[index].state = .cancelled
            items[index].errorText = "已取消导出"
        default:
            let reason = session?.error?.localizedDescription ?? "导出失败"
            items[index].state = .failed
            items[index].errorText = reason
        }
        persist()
    }

    private func fail(_ id: UUID, reason: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = .failed
        items[index].errorText = reason
        persist()
    }

    func cancel(_ item: DownloadItem) {
        sessions[item.id]?.cancelExport()
        timers[item.id]?.invalidate()
        timers.removeValue(forKey: item.id)
        sessions.removeValue(forKey: item.id)
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index].state = .cancelled
            items[index].errorText = "已取消导出"
            persist()
        }
    }

    func remove(_ item: DownloadItem) {
        cancel(item)
        if let url = item.destinationURL {
            try? FileManager.default.removeItem(at: url)
        }
        items.removeAll { $0.id == item.id }
        persist()
    }

    func clearCompleted() {
        for item in items where item.state == .completed {
            if let url = item.destinationURL { try? FileManager.default.removeItem(at: url) }
        }
        items.removeAll { $0.state == .completed }
        persist()
    }
}
