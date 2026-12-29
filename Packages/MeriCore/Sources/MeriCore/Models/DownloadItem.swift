import Foundation

/// 离线导出状态（U-04 / M4-4）
public enum DownloadState: String, Codable, Sendable {
    case waiting, exporting, completed, failed, cancelled
}

/// 离线导出条目：HLS/视频 → 本地 MP4 → 「共享文件」导出。
public struct DownloadItem: Identifiable, Codable, Sendable {
    public var id: UUID = UUID()
    public var title: String
    public var sourceURL: URL
    public var destinationURL: URL?
    public var state: DownloadState
    public var progress: Double
    public var fileSize: Int64
    public var errorText: String?
    public var createdAt: Date

    public init(id: UUID = UUID(), title: String, sourceURL: URL, destinationURL: URL? = nil,
                state: DownloadState = .waiting, progress: Double = 0,
                fileSize: Int64 = 0, errorText: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.sourceURL = sourceURL
        self.destinationURL = destinationURL
        self.state = state
        self.progress = progress
        self.fileSize = fileSize
        self.errorText = errorText
        self.createdAt = createdAt
    }
}
