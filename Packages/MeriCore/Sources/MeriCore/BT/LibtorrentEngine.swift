import Foundation
import CLibtorrent

/// libtorrent 2.x 引擎（M2-3，T-02/T-03）：
/// - 通过 `CLibtorrent`（mt_* C ABI 门面）驱动真实 BT 传输
/// - 边下边播：`streamURL` 注册 127.0.0.1 byte-range 流 + 头尾预载（moov atom 策略）
/// - 状态以快照轮询（session 内部 alert 线程维护，无跨语言回调）
public final class LibtorrentEngine: TorrentEngine, @unchecked Sendable {

    public let streamServer: LocalStreamService
    private let lock = NSLock()
    private var session: OpaquePointer?
    private var taskIDToIndex: [String: Int32] = [:]
    private var indexToTaskID: [Int32: String] = [:]
    private let savePath: URL

    /// 头尾预载量（moov atom 通常在文件头或尾）
    public var headPreloadBytes: Int64 = 2 * 1024 * 1024
    public var tailPreloadBytes: Int64 = 1 * 1024 * 1024

    public init(savePath: URL, streamServer: LocalStreamService = POSIXStreamServer()) throws {
        self.savePath = savePath
        self.streamServer = streamServer
        try FileManager.default.createDirectory(at: savePath, withIntermediateDirectories: true)

        var err = [CChar](repeating: 0, count: 512)
        guard let session = savePath.path.withCString({ mt_session_create($0, &err, 512) }) else {
            throw TorrentError.sessionInitFailed(String(cString: err))
        }
        self.session = session
    }

    /// 同步临界区包装：避免 async 上下文中直接调用 NSLock.lock/unlock
    ///（Swift 6 并发检查中已不可用；临界区仅含字典维护与轻量 C 调用，无 await）
    @discardableResult
    private func withStateLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    deinit {
        if let session {
            mt_session_destroy(session)
        }
    }

    // MARK: - TorrentEngine

    public func add(magnet: MagnetParser.Magnet, name: String?) async throws -> TorrentTask {
        let taskID = "bt::\(magnet.infoHash)"
        _ = try withStateLock { () -> Int32 in
            if taskIDToIndex[taskID] != nil {
                throw TorrentError.duplicateTask(taskID)
            }
            let uri = buildMagnetURI(magnet)
            var err = [CChar](repeating: 0, count: 512)
            let idx = uri.withCString { mt_add_magnet(session, $0, &err, 512) }
            guard idx >= 0 else {
                throw TorrentError.addFailed(String(cString: err))
            }
            taskIDToIndex[taskID] = idx
            indexToTaskID[idx] = taskID
            return idx
        }

        var task = TorrentTask(infoHash: magnet.infoHash, name: name ?? magnet.displayName ?? taskID)
        task.state = .checking   // 磁力任务先经历元数据阶段（映射为 checking）
        return task
    }

    public func add(torrentFile: Data, name: String?) async throws -> TorrentTask {
        // mt_add_torrent_file 接受磁盘路径；Data 先落临时文件
        let tmp = savePath.appendingPathComponent(".import-\(UUID().uuidString).torrent")
        try torrentFile.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        var err = [CChar](repeating: 0, count: 512)
        let index = tmp.path.withCString { mt_add_torrent_file(session, $0, &err, 512) }
        guard index >= 0 else {
            throw TorrentError.addFailed(String(cString: err))
        }
        // infoHash 由 libtorrent 解析 .torrent 得到（状态快照）
        let snapshot = pollStatus()
        let entry = snapshot.first { $0.task_index == index }
        let infoHash = entry.map { cstr($0.info_hash) } ?? ""
        let displayName = entry.map { cstr($0.name) }
        let taskID = infoHash.isEmpty ? "bt::raw-\(index)" : "bt::\(infoHash)"
        withStateLock {
            taskIDToIndex[taskID] = index
            indexToTaskID[index] = taskID
        }
        return TorrentTask(infoHash: infoHash.isEmpty ? "raw-\(index)" : infoHash,
                           name: name ?? displayName ?? taskID,
                           state: .checking)
    }

    public func selectFiles(taskID: String, fileIDs: Set<Int>) throws {
        try withStateLock {
            guard let index = taskIDToIndex[taskID] else { throw TorrentError.taskNotFound(taskID) }
            // out = nil 时 C 门面返回文件总数（count-only 查询）
            let total = mt_poll_files(session, index, nil, 1)
            guard total > 0 else { return }   // 元数据未就绪
            var entries = [mt_file_entry](repeating: mt_file_entry(), count: Int(total))
            entries.withUnsafeMutableBufferPointer { buffer in
                _ = mt_poll_files(session, index, buffer.baseAddress, total)
            }
            for entry in entries {
                let priority: Int32 = fileIDs.contains(Int(entry.file_index)) ? 4 : 0
                mt_set_file_priority(session, index, entry.file_index, priority)
            }
        }
    }

    /// 追加用户提供的 Tracker（不内置任何公开 Tracker），用于 DHT 不通时加速发现 peer。
    public func addTracker(taskID: String, url: String) throws {
        try withStateLock {
            guard let index = taskIDToIndex[taskID] else { throw TorrentError.taskNotFound(taskID) }
            var err = [CChar](repeating: 0, count: 512)
            let rc = url.withCString { mt_add_tracker(session, index, $0, &err, 512) }
            guard rc >= 0 else {
                throw TorrentError.addFailed(String(cString: err))
            }
        }
    }

    /// DHT 路由表节点数（0 表示 DHT 尚未连通）。
    public func dhtNodeCount() -> Int {
        Int(mt_session_dht_nodes(session))
    }

    public func pause(taskID: String) throws {
        try withStateLock {
            guard let index = taskIDToIndex[taskID] else { throw TorrentError.taskNotFound(taskID) }
            mt_pause(session, index)
        }
    }

    public func resume(taskID: String) throws {
        try withStateLock {
            guard let index = taskIDToIndex[taskID] else { throw TorrentError.taskNotFound(taskID) }
            mt_resume(session, index)
        }
    }

    public func remove(taskID: String) throws {
        try withStateLock {
            guard let index = taskIDToIndex[taskID] else { throw TorrentError.taskNotFound(taskID) }
            mt_remove(session, index, 0)   // 默认保留已下载数据
            taskIDToIndex.removeValue(forKey: taskID)
            indexToTaskID.removeValue(forKey: index)
            streamServer.unregisterStream(taskID: taskID)
        }
    }

    public func snapshot(taskID: String) async -> TorrentTask? {
        let index = self.index(for: taskID)
        guard let index else { return nil }
        guard let entry = pollStatus().first(where: { $0.task_index == index }) else {
            return nil
        }
        return mapToTask(entry, files: fetchFiles(index: index))
    }

    public func streamURL(taskID: String, fileID: Int) async throws -> URL {
        let index = self.index(for: taskID)
        guard let index else { throw TorrentError.taskNotFound(taskID) }
        let files = fetchFiles(index: index)
        guard fileID >= 0, fileID < files.count else {
            throw TorrentError.fileNotFound(fileID)
        }
        let entry = files[fileID]

        // 头尾预载（moov atom 策略）：小文件头=全量
        let head = min(headPreloadBytes, entry.size)
        let tail = entry.size > head + tailPreloadBytes ? tailPreloadBytes : 0
        mt_prioritize_head_tail(session, index, Int32(fileID), head, tail)

        return streamServer.registerStream(
            taskID: taskID, fileID: fileID, totalSize: entry.size,
            readyRun: { [weak self] offset, want in
                guard let self, let session = self.session,
                      let index = self.index(for: taskID) else { return 0 }
                return mt_ready_run(session, index, Int32(fileID), offset, want)
            },
            reader: { [weak self] offset, length in
                guard let self, let session = self.session,
                      let index = self.index(for: taskID), length > 0 else { return nil }
                var buffer = [UInt8](repeating: 0, count: Int(length))
                let read = buffer.withUnsafeMutableBufferPointer { buf in
                    mt_read_file(session, index, Int32(fileID), offset,
                                 buf.baseAddress, length)
                }
                guard read > 0 else { return nil }
                return Data(buffer.prefix(Int(read)))
            }
        )
    }

    /// 全部任务快照（UI 轮询用）
    public func allTasks() -> [TorrentTask] {
        let snapshot = pollStatus()
        return snapshot.map { entry in
            let files = fetchFiles(index: entry.task_index)
            return mapToTask(entry, files: files)
        }.sorted { $0.addedAt > $1.addedAt }
    }

    // MARK: - 内部

    private func index(for taskID: String) -> Int32? {
        withStateLock { taskIDToIndex[taskID] }
    }

    private func pollStatus(max: Int = 64) -> [mt_task_status] {
        var entries = [mt_task_status](repeating: mt_task_status(), count: max)
        let count = entries.withUnsafeMutableBufferPointer { buffer in
            mt_poll_status(session, buffer.baseAddress, Int32(max))
        }
        return Array(entries.prefix(Int(count)))
    }

    private func fetchFiles(index: Int32) -> [TorrentFile] {
        let total = mt_poll_files(session, index, nil, 1)   // count-only
        guard total > 0 else { return [] }
        var entries = [mt_file_entry](repeating: mt_file_entry(), count: Int(total))
        entries.withUnsafeMutableBufferPointer { buffer in
            _ = mt_poll_files(session, index, buffer.baseAddress, total)
        }
        return entries.map {
            TorrentFile(id: Int($0.file_index), path: cstr($0.path), size: $0.size)
        }
    }

    private func mapToTask(_ entry: mt_task_status, files: [TorrentFile]) -> TorrentTask {
        let stateString = cstr(entry.state)
        let errorText = cstr(entry.error)
        let hasMetadata = entry.has_metadata != 0

        let state: TaskState
        if entry.is_paused != 0 {
            state = .paused
        } else if !errorText.isEmpty {
            state = .error
        } else if stateString == "seeding" || stateString == "finished" {
            state = .completed
        } else if stateString == "downloading_metadata" || (!hasMetadata && files.isEmpty) {
            state = .checking
        } else {
            state = .downloading
        }

        return TorrentTask(
            infoHash: cstr(entry.info_hash),
            name: cstr(entry.name),
            files: files,
            selectedFiles: Set(files.filter { $0.isVideo }.map { $0.id }),
            progress: entry.progress,
            downloadRate: entry.download_rate,
            uploadRate: entry.upload_rate,
            peers: Int(entry.num_peers),
            state: state
        )
    }

    private func buildMagnetURI(_ magnet: MagnetParser.Magnet) -> String {
        // .urlQueryAllowed 包含 & 与 =，直接编码 tracker 会将其查询参数截断，
        // 导致带 passkey 的 tracker 认证失败、磁力任务 0 连接。
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+;"))
        var uri = "magnet:?xt=urn:btih:\(magnet.infoHash)"
        if let name = magnet.displayName {
            uri += "&dn=\(name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name)"
        }
        for tracker in magnet.trackers {
            uri += "&tr=\(tracker.addingPercentEncoding(withAllowedCharacters: allowed) ?? tracker)"
        }
        return uri
    }
}

/// C 固定数组（char[N]）在 Swift 导入为巨型 tuple，经指针重解释转 String
func cstr<T>(_ value: T) -> String {
    withUnsafePointer(to: value) { pointer in
        String(cString: UnsafeRawPointer(pointer).assumingMemoryBound(to: CChar.self))
    }
}
