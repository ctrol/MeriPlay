import Foundation

// MARK: - 观看历史 / 继续观看 / 追剧（U-01 / U-02 / P-06，M4-1）

/// 观看记录条目：统一 ID + 断点位置 + 最近一次起播信息（用于「继续观看」一键续播）。
public struct WatchHistoryEntry: Identifiable, Codable, Sendable {
    public var id: String
    public var sourceId: String
    public var originId: String
    public var title: String
    public var coverURL: URL?
    public var episodeID: String?
    public var episodeName: String?
    public var lineName: String?
    public var position: Double
    public var duration: Double
    public var updatedAt: Date
    public var playbackURL: URL?
    public var playbackHeaders: [String: String]
    public var siteKey: String?

    public var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }

    public init(id: String, sourceId: String, originId: String, title: String,
                coverURL: URL? = nil, episodeID: String? = nil, episodeName: String? = nil,
                lineName: String? = nil, position: Double = 0, duration: Double = 0,
                updatedAt: Date = Date(), playbackURL: URL? = nil,
                playbackHeaders: [String: String] = [:], siteKey: String? = nil) {
        self.id = id
        self.sourceId = sourceId
        self.originId = originId
        self.title = title
        self.coverURL = coverURL
        self.episodeID = episodeID
        self.episodeName = episodeName
        self.lineName = lineName
        self.position = position
        self.duration = duration
        self.updatedAt = updatedAt
        self.playbackURL = playbackURL
        self.playbackHeaders = playbackHeaders
        self.siteKey = siteKey
    }

    /// 构造稳定历史键：`<sourceId>::<originId>` 后可选附加线路与集名
    public static func makeID(sourceId: String, originId: String,
                              lineName: String? = nil, episodeName: String? = nil) -> String {
        var key = unifiedID(sourceId: sourceId, originId: originId)
        if let lineName, !lineName.isEmpty { key += "::\(lineName)" }
        if let episodeName, !episodeName.isEmpty { key += "::\(episodeName)" }
        return key
    }
}

/// 追剧条目：按统一 ID 跨源保存，remark 变化标识「有更新」。
public struct FollowEntry: Identifiable, Codable, Sendable {
    public var id: String
    public var sourceId: String
    public var originId: String
    public var title: String
    public var coverURL: URL?
    public var remark: String?
    public var lastSeenRemark: String?
    public var addedAt: Date
    public var siteKey: String?

    public var hasUpdate: Bool {
        guard let remark, let seen = lastSeenRemark else { return false }
        return remark != seen
    }

    public init(id: String, sourceId: String, originId: String, title: String,
                coverURL: URL? = nil, remark: String? = nil, lastSeenRemark: String? = nil,
                addedAt: Date = Date(), siteKey: String? = nil) {
        self.id = id
        self.sourceId = sourceId
        self.originId = originId
        self.title = title
        self.coverURL = coverURL
        self.remark = remark
        self.lastSeenRemark = lastSeenRemark
        self.addedAt = addedAt
        self.siteKey = siteKey
    }
}

/// 观看历史与追剧持久化存储（JSON 原子写入，上限保护，线程安全）。
public final class PlaybackStore: @unchecked Sendable {
    private let store: JSONFileStore
    private let lock = NSLock()
    private var history: [WatchHistoryEntry] = []
    private var follows: [FollowEntry] = []
    /// 历史条数上限，避免长期侧载使用导致文件膨胀
    public static let historyLimit = 200
    public static let followLimit = 300

    public init(store: JSONFileStore) {
        self.store = store
        lock.lock()
        if let savedHistory = store.load([WatchHistoryEntry].self, from: "history.json") {
            history = savedHistory.sorted { $0.updatedAt > $1.updatedAt }
        }
        if let savedFollows = store.load([FollowEntry].self, from: "follows.json") {
            follows = savedFollows
        }
        lock.unlock()
    }

    // MARK: 观看历史

    public func allHistory() -> [WatchHistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        return history
    }

    public func entry(id: String) -> WatchHistoryEntry? {
        lock.lock()
        defer { lock.unlock() }
        return history.first { $0.id == id }
    }

    /// 新增或更新记录（同 id 覆盖并重排到最前）
    public func record(_ entry: WatchHistoryEntry) {
        lock.lock()
        history.removeAll { $0.id == entry.id }
        history.insert(entry, at: 0)
        if history.count > Self.historyLimit {
            history = Array(history.prefix(Self.historyLimit))
        }
        store.save(history, to: "history.json")
        lock.unlock()
    }

    /// 仅更新进度与时长，保留标题/起播链接等元数据
    public func updateProgress(id: String, position: Double, duration: Double) {
        lock.lock()
        guard let index = history.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        history[index].position = max(0, position)
        if duration > 0 { history[index].duration = duration }
        history[index].updatedAt = Date()
        store.save(history, to: "history.json")
        lock.unlock()
    }

    /// 可续播条目：进度 2%–95%，按最近观看排序
    public func continueWatching(limit: Int = 1) -> [WatchHistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        return history
            .filter { $0.progress >= 0.02 && $0.progress <= 0.95 && $0.playbackURL != nil }
            .prefix(limit)
            .map { $0 }
    }

    public func removeHistory(id: String) {
        lock.lock()
        history.removeAll { $0.id == id }
        store.save(history, to: "history.json")
        lock.unlock()
    }

    public func clearHistory() {
        lock.lock()
        history = []
        store.save(history, to: "history.json")
        lock.unlock()
    }

    // MARK: 追剧

    public func allFollows() -> [FollowEntry] {
        lock.lock()
        defer { lock.unlock() }
        return follows
    }

    public func isFollowed(id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return follows.contains { $0.id == id }
    }

    /// 切换关注状态，返回切换后的状态
    @discardableResult
    public func toggleFollow(_ entry: FollowEntry) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let index = follows.firstIndex(where: { $0.id == entry.id }) {
            follows.remove(at: index)
            store.save(follows, to: "follows.json")
            return false
        }
        follows.insert(entry, at: 0)
        if follows.count > Self.followLimit {
            follows = Array(follows.prefix(Self.followLimit))
        }
        store.save(follows, to: "follows.json")
        return true
    }

    public func removeFollow(id: String) {
        lock.lock()
        follows.removeAll { $0.id == id }
        store.save(follows, to: "follows.json")
        lock.unlock()
    }

    /// 列表刷新时记录最新角标，保留 `lastSeenRemark` 以便判定「有更新」
    public func updateRemark(id: String, remark: String?) {
        lock.lock()
        guard let index = follows.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        guard follows[index].remark != remark else {
            lock.unlock()
            return
        }
        follows[index].remark = remark
        store.save(follows, to: "follows.json")
        lock.unlock()
    }

    /// 进入详情时记录当前 remark，清除「有更新」标记
    public func markRemarkSeen(id: String, remark: String?) {
        lock.lock()
        guard let index = follows.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        follows[index].lastSeenRemark = remark
        follows[index].remark = remark
        store.save(follows, to: "follows.json")
        lock.unlock()
    }
}
