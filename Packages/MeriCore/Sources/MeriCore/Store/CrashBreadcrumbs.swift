import Foundation

/// 崩溃面包屑：启用/预检/加载第三方模块时，每一步前后同步落盘。
///
/// 真机闪退没有崩溃日志时，靠猜无法定位。面包屑文件用 JSON Lines
/// 追加写，每条 write + fsync 后才执行下一步；进程若在某一步崩溃，
/// 下次启动安全模式横幅能直接显示「最后完成到哪一步」，
/// 用户把那一行发回来即可定位到具体代码段。
public struct CrashBreadcrumb: Codable, Equatable, Sendable {
    public var timestamp: Date
    /// 机器可读步骤名，如 `engine.eval.main.start`
    public var step: String
    /// 补充信息（模块 id/名称等），不含敏感数据
    public var detail: String

    public init(timestamp: Date, step: String, detail: String) {
        self.timestamp = timestamp
        self.step = step
        self.detail = detail
    }

    /// 给用户看的中文步骤说明（横幅与诊断信息共用）
    public var label: String {
        CrashBreadcrumbStore.label(for: step)
    }
}

public final class CrashBreadcrumbStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()

    public init(directory: URL) {
        self.fileURL = directory.appendingPathComponent("crash-breadcrumbs.jsonl")
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
    }

    /// 开始一次新的启用/加载会话：清掉旧面包屑，避免上次的记录
    /// 被误认为本次崩溃位置。清完立刻写第一条。
    public func beginSession(step: String, detail: String = "") {
        lock.lock()
        try? FileManager.default.removeItem(at: fileURL)
        lock.unlock()
        record(step: step, detail: detail)
    }

    /// 同步追加一条面包屑并 fsync。调用方应在执行下一步之前调用，
    /// 这样崩溃时文件里最后一条就是崩溃发生的步骤。
    public func record(step: String, detail: String = "") {
        let crumb = CrashBreadcrumb(timestamp: Date(), step: step, detail: detail)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var data = try? encoder.encode(crumb) else { return }
        data.append(0x0A) // \n
        lock.lock()
        defer { lock.unlock() }
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
        try? handle.synchronize()
    }

    public func all() -> [CrashBreadcrumb] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL),
              let text = String(data: data, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").compactMap {
            try? decoder.decode(CrashBreadcrumb.self, from: Data($0.utf8))
        }
    }

    public func last() -> CrashBreadcrumb? { all().last }

    /// 会话是否已正常结束（启用完成/失败已处理）。
    /// 已结束的面包屑不代表崩溃位置，下次启动不应展示。
    public var sessionCompleted: Bool {
        guard let last = last() else { return true }
        return last.step.hasSuffix(".completed") || last.step.hasSuffix(".handled")
    }

    /// 可复制的诊断文本：全部面包屑 + 调用方附加信息。
    public func diagnosticText(extra: [String] = []) -> String {
        let formatter = ISO8601DateFormatter()
        var lines = extra
        lines.append("面包屑（\(all().count) 条）：")
        for crumb in all() {
            lines.append("\(formatter.string(from: crumb.timestamp)) \(crumb.step)"
                + (crumb.detail.isEmpty ? "" : " \(crumb.detail)"))
        }
        return lines.joined(separator: "\n")
    }

    public static func label(for step: String) -> String {
        switch step {
        case "toggle.received": return "点击启用开关"
        case "enable.preflight.start": return "预检开始"
        case "preflight.files.loaded": return "预检：模块文件已读取"
        case "preflight.bridge.ready": return "预检：宿主桥接已准备"
        case "preflight.engine.init": return "预检：引擎已创建"
        case "engine.load.start": return "引擎：开始加载模块"
        case "engine.runtime.create.start": return "引擎：创建 JS 运行时"
        case "engine.runtime.create.done": return "引擎：JS 运行时已创建"
        case "engine.context.create.start": return "引擎：创建 JS 上下文"
        case "engine.context.create.done": return "引擎：JS 上下文已创建"
        case "engine.host.register.start": return "引擎：注册 host 接口"
        case "engine.host.register.done": return "引擎：host 接口已注册"
        case "engine.eval.bootstrap.start": return "引擎：执行 CommonJS 引导"
        case "engine.eval.bootstrap.done": return "引擎：CommonJS 引导完成"
        case "engine.eval.main.start": return "引擎：执行 main.js 顶层代码"
        case "engine.eval.main.done": return "引擎：main.js 顶层代码完成"
        case "engine.eval.exports.start": return "引擎：读取 module.exports"
        case "engine.eval.exports.done": return "引擎：module.exports 已读取"
        case "engine.eval.manifest.start": return "引擎：解析 manifest"
        case "engine.eval.manifest.done": return "引擎：manifest 已解析"
        case "engine.detect.done": return "引擎：契约判定完成"
        case "engine.load.done": return "引擎：模块加载完成"
        case "engine.categories.start": return "引擎：调用 categories()"
        case "engine.categories.done": return "引擎：categories() 返回"
        case "engine.catalog.start": return "引擎：调用 catalogPage()"
        case "engine.catalog.done": return "引擎：catalogPage() 返回"
        case "preflight.categories.start": return "预检：调用 categories()"
        case "preflight.categories.done": return "预检：categories() 返回"
        case "preflight.done": return "预检通过"
        case "preflight.failed.handled": return "预检失败（已处理）"
        case "enable.persist.start": return "落盘启用状态"
        case "enable.persist.done": return "启用状态已落盘"
        case "enable.switch.start": return "切换当前源"
        case "enable.switch.done": return "当前源已切换"
        case "home.reload.start": return "首页开始加载"
        case "home.engine.create.start": return "首页：创建正式引擎"
        case "home.engine.create.done": return "首页：正式引擎已创建"
        case "home.categories.start": return "首页：调用 categories()"
        case "home.categories.done": return "首页：categories() 返回"
        case "home.catalog.start": return "首页：调用 catalogPage()"
        case "home.catalog.done": return "首页：catalogPage() 返回"
        case "enable.completed": return "启用全流程完成"
        default: return step
        }
    }
}
