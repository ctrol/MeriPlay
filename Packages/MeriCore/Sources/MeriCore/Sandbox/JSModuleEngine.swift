import Foundation

/// GuoApp 模块执行引擎协议（api 1/2 四能力，§3.2 接口契约）。
/// `QuickJSRuntime`（M2 C 桥接）与 `NativeDeclaredEngine`（纯配置模块）都实现该协议。
public protocol JSModuleEngine: AnyObject, Sendable {
    func categories() async throws -> [MediaCategory]
    func catalogPage(category: String, page: Int) async throws -> (list: [MediaItem], hasMore: Bool)
    func detail(id: String) async throws -> MediaDetail
    func resolveMedia(episodeID: String) async throws -> MediaSource
}

public enum SandboxError: Error, LocalizedError {
    case contextQuotaExceeded          // 上下文池已满（≤6，FIFO）
    case executionTimeout              // 指令配额/超时杀上下文
    case memoryLimitExceeded
    case capabilityDenied(String)      // 能力未声明
    case notImplemented(String)        // 引擎暂未实现（M2 接入 QuickJS 后补齐）
    case scriptFailure(String)         // JS 抛错 / QuickJS 异常
    case invalidExport(String)         // 模块导出不符合 api 1/2 契约
    case bridgeNotInstalled            // host 桥接未安装

    public var errorDescription: String? {
        switch self {
        case .contextQuotaExceeded: return "JS 上下文池已满（上限 6）"
        case .executionTimeout: return "脚本执行超时，上下文已销毁"
        case .memoryLimitExceeded: return "脚本内存配额超限"
        case .capabilityDenied(let c): return "模块未声明能力：\(c)"
        case .notImplemented(let what): return "执行引擎暂不支持：\(what)"
        case .scriptFailure(let msg): return "模块脚本错误：\(msg)"
        case .invalidExport(let what): return "模块导出不符契约：\(what)"
        case .bridgeNotInstalled: return "host 桥接未安装"
        }
    }
}
