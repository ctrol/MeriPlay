import Foundation

/// QuickJS-NG 运行时接口（S-12）。
/// M2 将以预编译 `QuickJS.xcframework`（MIT，按 tag+SHA-256 下载）实现该协议：
/// `JS_Eval` 解释执行、`js_std_set_interrupt_handler` 指令配额中断、内存配额（JS_SetMemoryLimit）。
/// 每模块独立上下文，无 JIT、无文件/进程能力，网络仅经 HostBridge 白名单出口。
public protocol QuickJSRuntime: AnyObject {
    var moduleID: String { get }
    /// 在沙箱上下文内解释执行一段脚本（CommonJS 包裹由实现负责）
    func evaluate(_ script: String) throws
    /// 注册 host.* 桥接对象
    func installBridge(_ bridge: HostBridgeProtocol)
    /// 注入模块代码（main.js）并完成 require 环境初始化
    func loadModule(mainJS: String, manifestJSON: String) throws
    /// 销毁上下文（内存/超时异常或卸载模块时）
    func destroy()
}

/// 上下文池（§3.4）：同一时刻最多 6 个，FIFO 淘汰。
public final class QuickJSContextPool: @unchecked Sendable {
    public static let shared = QuickJSContextPool()
    public let maxContexts = 6

    private let lock = NSLock()
    private var contexts: [String: QuickJSRuntime] = [:]
    private var order: [String] = []   // FIFO

    public init() {}

    public func acquire(moduleID: String, make: (String) -> QuickJSRuntime) throws -> QuickJSRuntime {
        lock.lock()
        defer { lock.unlock() }
        if let existing = contexts[moduleID] { return existing }
        if contexts.count >= maxContexts, let oldest = order.first {
            contexts[oldest]?.destroy()
            contexts.removeValue(forKey: oldest)
            order.removeFirst()
        }
        let runtime = make(moduleID)
        contexts[moduleID] = runtime
        order.append(moduleID)
        return runtime
    }

    public func destroy(moduleID: String) {
        lock.lock()
        defer { lock.unlock() }
        contexts[moduleID]?.destroy()
        contexts.removeValue(forKey: moduleID)
        order.removeAll { $0 == moduleID }
    }

    public func activeCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return contexts.count
    }
}

/// 沙箱配额配置
public struct SandboxLimits: Sendable {
    /// 内存上限（字节）
    public var memoryLimit: Int = 16 * 1024 * 1024
    /// 单次执行超时（秒）
    public var executionTimeout: TimeInterval = 8
    /// 单模块规则缓存 TTL（秒）
    public var ruleCacheTTL: TimeInterval = 24 * 3600

    public init() {}
}
