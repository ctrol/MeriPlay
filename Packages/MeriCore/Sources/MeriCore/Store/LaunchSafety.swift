import Foundation

/// 启动安全模式（崩溃循环止血）。
///
/// 背景：第三方 GuoApp 模块在启用/切换时若于真机崩溃，启用状态与当前源
/// 已持久化，下次启动首页会自动再次加载该模块，形成「一打开就闪退」的
/// 崩溃循环，用户连停用它的机会都没有。
///
/// 机制：一个同步落盘（write + fsync）的标记文件。
/// - `beginLaunch()`：启动最早期调用。若标记文件已存在，说明上次启动
///   没有走到稳定点（崩溃/被杀），返回评估结果供 App 进入安全模式；
///   随后写入本次启动标记。
/// - `markLaunchStable()`：首页稳定展示后调用，清掉启动标记
///   （但不清除进行中的模块试运行标记）。
/// - `beginModuleTrial(id)` / `endModuleTrial(id)`：启用/切换/加载
///   第三方模块前写标记（记录嫌疑模块 id），成功或已处理失败后清除。
///   若进程在试运行期间崩溃，下次启动能准确指出嫌疑模块并停用它，
///   而不是把全部模块都打入冷宫。
///
/// 标记必须同步落盘：UserDefaults 的异步持久化在崩溃时可能丢失，
/// 故用文件 + FileHandle.synchronize()。
public final class LaunchSafety: @unchecked Sendable {
    public struct Assessment: Equatable, Sendable {
        /// 上次启动未走到稳定点（崩溃循环嫌疑）
        public let crashedLastLaunch: Bool
        /// 上次崩溃时正在试运行的模块 id（若有记录）
        public let suspectModuleID: String?
        public init(crashedLastLaunch: Bool, suspectModuleID: String?) {
            self.crashedLastLaunch = crashedLastLaunch
            self.suspectModuleID = suspectModuleID
        }
    }

    private struct Marker: Codable {
        var startedAt: Date
        var trialModuleID: String?
    }

    private let fileURL: URL
    private let lock = NSLock()

    public init(directory: URL) {
        self.fileURL = directory.appendingPathComponent("launch-safety.json")
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
    }

    /// 启动最早期调用：评估上次启动，并写入本次启动标记。
    @discardableResult
    public func beginLaunch() -> Assessment {
        lock.lock()
        defer { lock.unlock() }
        let previous = readMarkerLocked()
        writeMarkerLocked(Marker(startedAt: Date(), trialModuleID: nil))
        return Assessment(
            crashedLastLaunch: previous != nil,
            suspectModuleID: previous?.trialModuleID)
    }

    /// 首页稳定后调用：清启动标记；试运行标记保留（模块加载可能还在途）。
    public func markLaunchStable() {
        lock.lock()
        defer { lock.unlock() }
        guard let marker = readMarkerLocked() else { return }
        if marker.trialModuleID == nil {
            removeMarkerLocked()
        }
        // 有试运行标记时保留整个文件：崩溃后仍能指出嫌疑模块，
        // endModuleTrial 会在试运行结束时清除。
    }

    /// 启用/切换/加载第三方模块前调用（同步落盘后才真正执行模块代码）。
    public func beginModuleTrial(moduleID: String) {
        lock.lock()
        defer { lock.unlock() }
        writeMarkerLocked(Marker(startedAt: Date(), trialModuleID: moduleID))
    }

    /// 模块试运行成功、或失败已被处理（错误态展示）后调用。
    public func endModuleTrial(moduleID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let marker = readMarkerLocked(),
              marker.trialModuleID == moduleID else { return }
        removeMarkerLocked()
    }

    /// 当前是否存在试运行标记（诊断/测试用）。
    public var currentTrialModuleID: String? {
        lock.lock()
        defer { lock.unlock() }
        return readMarkerLocked()?.trialModuleID
    }

    // MARK: - 落盘

    private func readMarkerLocked() -> Marker? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Marker.self, from: data)
    }

    private func writeMarkerLocked(_ marker: Marker) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(marker) else { return }
        // 直接覆写 + fsync，确保崩溃前标记已在磁盘上（atomic rename
        // 在崩溃窗口同样安全，但覆写更简单且文件极小）。
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        try? handle.truncate(atOffset: 0)
        try? handle.write(contentsOf: data)
        try? handle.synchronize()
    }

    private func removeMarkerLocked() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
