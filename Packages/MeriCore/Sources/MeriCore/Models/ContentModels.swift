import Foundation

// MARK: - 统一内容模型（§2.2 / §3.2）

/// 统一 ID：`<sourceId>::<originId>`
public func unifiedID(sourceId: String, originId: String) -> String {
    "\(sourceId)::\(originId)"
}

public struct MediaCategory: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    /// FongMi 风格筛选条（地区/年份/类型/排序），key→可选值
    public var filters: [String: [String]]

    public init(id: String, name: String, filters: [String: [String]] = [:]) {
        self.id = id
        self.name = name
        self.filters = filters
    }
}

public struct MediaItem: Identifiable, Hashable, Codable, Sendable {
    public var id: String          // unifiedID
    public var sourceId: String
    public var originId: String
    public var title: String
    public var cover: URL?
    public var remark: String?     // 角标：更新到 xx 集 / 4K 等
    public var categoryId: String?
    public var year: String?
    public var area: String?
    public var rating: Double?

    public init(sourceId: String, originId: String, title: String, cover: URL? = nil,
                remark: String? = nil, categoryId: String? = nil, year: String? = nil,
                area: String? = nil, rating: Double? = nil) {
        self.id = unifiedID(sourceId: sourceId, originId: originId)
        self.sourceId = sourceId
        self.originId = originId
        self.title = title
        self.cover = cover
        self.remark = remark
        self.categoryId = categoryId
        self.year = year
        self.area = area
        self.rating = rating
    }
}

public struct Episode: Identifiable, Hashable, Codable, Sendable {
    public var id: String          // unifiedID + ::ep<index>
    public var name: String
    /// 所在线路名（vod_play_from）
    public var lineName: String
    /// 原始播放页 URL 或 JS 蜘蛛的 episode id
    public var raw: String

    public init(sourceId: String, originId: String, name: String, lineName: String, raw: String) {
        self.id = unifiedID(sourceId: sourceId, originId: originId) + "::ep:\(lineName):\(name)"
        self.name = name
        self.lineName = lineName
        self.raw = raw
    }
}

public struct MediaDetail: Codable, Sendable {
    public var item: MediaItem
    public var description: String?
    public var actors: [String]?
    public var directors: [String]?
    /// 线路名 → 选集
    public var lines: [String: [Episode]]
    public var isFollowed: Bool = false

    public init(item: MediaItem, description: String? = nil, actors: [String]? = nil,
                directors: [String]? = nil, lines: [String: [Episode]] = [:]) {
        self.item = item
        self.description = description
        self.actors = actors
        self.directors = directors
        self.lines = lines
    }
}

// MARK: - 播放

/// 播放源格式（驱动 EngineScheduler，§3.1）
public enum MediaFormat: String, Codable, Sendable {
    case hls, mp4, mov, mkv, avi, ts, flv, rtmp, rtsp, other

    public static func infer(urlString: String) -> MediaFormat {
        let lower = urlString.lowercased()
        if lower.contains(".m3u8") || lower.contains("format=m3u8") || lower.contains("/hls/") { return .hls }
        if lower.contains(".mp4") { return .mp4 }
        if lower.contains(".mov") { return .mov }
        if lower.contains(".mkv") { return .mkv }
        if lower.contains(".avi") { return .avi }
        if lower.contains(".ts") { return .ts }
        if lower.contains(".flv") { return .flv }
        if lower.hasPrefix("rtmp://") { return .rtmp }
        if lower.hasPrefix("rtsp://") { return .rtsp }
        return .other
    }
}

public struct MediaSource: Sendable {
    public var url: URL
    public var headers: [String: String]
    public var format: MediaFormat
    /// 需经 parse 链路（FongMi parses）
    public var needsParse: Bool
    public var parserName: String?
    public var subtitles: [SubtitleTrack]
    public var danmakuURL: URL?
    /// 跳过片头/片尾（秒）
    public var skipIntro: TimeInterval?
    public var skipOutro: TimeInterval?
    public var title: String

    public init(url: URL, headers: [String: String] = [:], format: MediaFormat,
                needsParse: Bool = false, parserName: String? = nil,
                subtitles: [SubtitleTrack] = [], danmakuURL: URL? = nil,
                skipIntro: TimeInterval? = nil, skipOutro: TimeInterval? = nil,
                title: String = "") {
        self.url = url
        self.headers = headers
        self.format = format
        self.needsParse = needsParse
        self.parserName = parserName
        self.subtitles = subtitles
        self.danmakuURL = danmakuURL
        self.skipIntro = skipIntro
        self.skipOutro = skipOutro
        self.title = title
    }
}

public struct SubtitleTrack: Identifiable, Hashable, Codable, Sendable {
    public var id: String { url.absoluteString }
    public var name: String
    public var url: URL
    public var language: String?

    public init(name: String, url: URL, language: String? = nil) {
        self.name = name
        self.url = url
        self.language = language
    }
}

public struct AudioTrack: Identifiable, Hashable, Sendable {
    public var id: Int
    public var name: String
    public init(id: Int, name: String) { self.id = id; self.name = name }
}

public enum PlaybackEvent: Sendable {
    case loading
    case playing
    case paused
    case buffering
    case finished
    case error(String)
    case engineSwitched(String)
}

/// 统一播放引擎协议（P-01 / P-11，§3.1 草案）
public protocol MeriPlayerEngine: AnyObject {
    var currentTime: TimeInterval { get }
    var duration: TimeInterval { get }
    func load(_ source: MediaSource, at position: TimeInterval) async throws
    func play()
    func pause()
    func seek(to: TimeInterval)
    func setRate(_ rate: Float)
    func setSubtitle(_ track: SubtitleTrack?)
    func setAudioTrack(_ track: AudioTrack?)
    func setPictureInPictureEnabled(_ enabled: Bool)
    func observe(_ handler: @escaping @Sendable (PlaybackEvent) -> Void)
}

// MARK: - 直播

public struct LiveGroup: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    public var channels: [Channel]
    public init(id: String, name: String, channels: [Channel]) {
        self.id = id; self.name = name; self.channels = channels
    }
}

/// 直播线路（元组不可 Codable，使用具名结构）
public struct ChannelLine: Codable, Hashable, Sendable {
    public var line: String
    public var url: URL
    public init(line: String, url: URL) { self.line = line; self.url = url }
}

public struct Channel: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    /// 多线路：`$线路名` 分段
    public var urls: [ChannelLine]
    public var logo: URL?
    public var epgURL: URL?

    public init(id: String, name: String, urls: [ChannelLine], logo: URL? = nil, epgURL: URL? = nil) {
        self.id = id; self.name = name; self.urls = urls; self.logo = logo; self.epgURL = epgURL
    }

    public static func == (lhs: Channel, rhs: Channel) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - BT / 磁力（§2.8）

public struct MagnetResult: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID = UUID()
    public var title: String
    public var size: Int64
    public var seeds: Int
    public var peers: Int
    public var magnet: URL
    public var torrentURL: URL?
    public var publishedAt: Date?

    public init(title: String, size: Int64, seeds: Int, peers: Int,
                magnet: URL, torrentURL: URL? = nil, publishedAt: Date? = nil) {
        self.title = title; self.size = size; self.seeds = seeds; self.peers = peers
        self.magnet = magnet; self.torrentURL = torrentURL; self.publishedAt = publishedAt
    }

    public static func == (lhs: MagnetResult, rhs: MagnetResult) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

public enum TaskState: String, Codable, Sendable {
    case checking, downloading, seeding, paused, completed, error
}

public struct TorrentFile: Identifiable, Hashable, Codable, Sendable {
    public var id: Int
    public var path: String
    public var size: Int64
    public var isVideo: Bool

    public init(id: Int, path: String, size: Int64) {
        self.id = id; self.path = path; self.size = size
        let ext = (path as NSString).pathExtension.lowercased()
        self.isVideo = ["mp4", "mkv", "avi", "ts", "mov", "flv", "wmv", "m4v"].contains(ext)
    }
}

public struct TorrentTask: Identifiable, Codable, Sendable {
    public var id: String { "bt::\(infoHash)" }
    public var infoHash: String
    public var name: String
    public var files: [TorrentFile]
    public var selectedFiles: Set<Int>
    public var progress: Double
    public var downloadRate: Int64
    public var uploadRate: Int64
    public var peers: Int
    public var state: TaskState
    public var streamURL: URL?
    public var addedAt: Date

    public init(infoHash: String, name: String, files: [TorrentFile] = [],
                selectedFiles: Set<Int> = [], progress: Double = 0,
                downloadRate: Int64 = 0, uploadRate: Int64 = 0, peers: Int = 0,
                state: TaskState = .checking, streamURL: URL? = nil, addedAt: Date = Date()) {
        self.infoHash = infoHash; self.name = name; self.files = files
        self.selectedFiles = selectedFiles; self.progress = progress
        self.downloadRate = downloadRate; self.uploadRate = uploadRate
        self.peers = peers; self.state = state; self.streamURL = streamURL
        self.addedAt = addedAt
    }
}
