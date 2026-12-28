import Foundation

/// BT 引擎接口（T-02/T-03，P1 接入 libtorrent 2.x 静态库）。
/// M1 定义契约与模拟实现；libtorrent 实现按 tag+SHA-256 预编译 XCFramework 引入。
public protocol TorrentEngine: AnyObject {
    /// 新建任务：解析种子（本地 .torrent 或 magnet）
    func add(magnet: MagnetParser.Magnet, name: String?) async throws -> TorrentTask
    func add(torrentFile: Data, name: String?) async throws -> TorrentTask
    /// 设置文件选择与下载优先级
    func selectFiles(taskID: String, fileIDs: Set<Int>) throws
    func pause(taskID: String) throws
    func resume(taskID: String) throws
    func remove(taskID: String) throws
    /// 轮询任务状态
    func snapshot(taskID: String) async -> TorrentTask?
    /// 全部任务快照（UI 定时刷新用）
    func allTasks() -> [TorrentTask]
    /// 边下边播：返回 127.0.0.1 byte-range 流地址
    func streamURL(taskID: String, fileID: Int) async throws -> URL
}

/// 本地流服务契约：BT 引擎按 piece 供数（reader 回调），播放器走 byte-range 请求。
/// 实现要点：Range 解析 → 分块就绪判定（readyRun）→ 未就绪区间挂起等待（流式）。
public protocol LocalStreamService: AnyObject {
    var listeningPort: Int { get }
    func start() throws
    func stop()
    /// 注册流。`reader` 返回 [offset, offset+length) 的数据（不足则返回实际长度）。
    /// `readyRun` 返回从 offset 起连续可读的字节数（未就绪返回 0 → 服务挂起等待）。
    @discardableResult
    func registerStream(taskID: String, fileID: Int, totalSize: Int64,
                        readyRun: @escaping (_ offset: Int64, _ want: Int64) -> Int64,
                        reader: @escaping (_ offset: Int64, _ length: Int64) -> Data?) -> URL
    func unregisterStream(taskID: String)
}

/// P1 前的占位实现：仅维护任务状态模型，供 UI/测试使用；不产生真实网络流量。
public final class StubTorrentEngine: TorrentEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [String: TorrentTask] = [:]

    public init() {}

    /// 同步临界区包装：避免 async 上下文中直接调用 NSLock.lock/unlock
    ///（Swift 6 并发检查中已不可用，且临界区内无 await，不会阻塞协作线程池）
    @discardableResult
    private func withStateLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    public func add(magnet: MagnetParser.Magnet, name: String?) async throws -> TorrentTask {
        let task = TorrentTask(
            infoHash: magnet.infoHash,
            name: name ?? magnet.displayName ?? "磁力任务 \(magnet.infoHash.prefix(8))",
            state: .checking
        )
        withStateLock { tasks[task.id] = task }
        return task
    }

    public func add(torrentFile: Data, name: String?) async throws -> TorrentTask {
        // .torrent 解析（bencode → infoHash）由 M2 libtorrent/bencode 模块承担
        throw SandboxError.notImplemented("bencode 解析（随 libtorrent 接入）")
    }

    public func selectFiles(taskID: String, fileIDs: Set<Int>) throws {
        mutate(taskID) { task in
            task.selectedFiles = fileIDs
            task.state = fileIDs.isEmpty ? .paused : .downloading
        }
    }

    public func pause(taskID: String) throws { mutate(taskID) { $0.state = .paused } }
    public func resume(taskID: String) throws { mutate(taskID) { if $0.state == .paused { $0.state = .downloading } } }

    public func remove(taskID: String) throws {
        withStateLock { tasks.removeValue(forKey: taskID) }
    }

    public func snapshot(taskID: String) async -> TorrentTask? {
        withStateLock { tasks[taskID] }
    }

    public func streamURL(taskID: String, fileID: Int) async throws -> URL {
        guard let task = await snapshot(taskID: taskID) else {
            throw TorrentError.taskNotFound(taskID)
        }
        return URL(string: "http://127.0.0.1:6199/\(task.infoHash)/\(fileID)/stream")!
    }

    public func allTasks() -> [TorrentTask] {
        withStateLock { tasks.values.sorted { $0.addedAt > $1.addedAt } }
    }

    func mutate(_ taskID: String, _ change: (inout TorrentTask) -> Void) {
        withStateLock {
            if var task = tasks[taskID] {
                change(&task)
                tasks[taskID] = task
            }
        }
    }
}

public enum TorrentError: Error, LocalizedError {
    case taskNotFound(String)
    case unauthorizedContent
    case sessionInitFailed(String)
    case duplicateTask(String)
    case addFailed(String)
    case fileNotFound(Int)

    public var errorDescription: String? {
        switch self {
        case .taskNotFound(let id): return "BT 任务不存在：\(id.prefix(12))…"
        case .unauthorizedContent: return "请确认内容为合法授权后再开始传输"
        case .sessionInitFailed(let msg): return "BT 会话初始化失败：\(msg)"
        case .duplicateTask(let id): return "任务已在列：\(id.prefix(12))…"
        case .addFailed(let msg): return "任务添加失败：\(msg)"
        case .fileNotFound(let id): return "文件不存在（fileID \(id)）"
        }
    }
}
