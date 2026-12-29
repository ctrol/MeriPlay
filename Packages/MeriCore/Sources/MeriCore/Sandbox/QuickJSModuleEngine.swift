import CQuickJS
import Foundation
#if canImport(os)
import os
#endif

/// 模块引擎关键步骤日志（真机闪退/卡死时在 Console 按 subsystem 过滤定位）
enum EngineLog {
    #if canImport(os)
    static let logger = Logger(subsystem: "com.meriplay.engine", category: "quickjs")
    static func info(_ message: String) { logger.info("\(message, privacy: .public)") }
    static func error(_ message: String) { logger.error("\(message, privacy: .public)") }
    #else
    static func info(_ message: String) {}
    static func error(_ message: String) {}
    #endif
}

/// JS 执行专用线程：GCD 工作线程栈仅约 512KB（iOS），真实模块的正则解析/
/// JSON.stringify/PoW 循环递归深度可能冲破原生栈直接 segfault（闪退），
/// 且 QuickJS 栈上限若大于线程栈也拦不住。故用 8MB 栈的专用串行线程执行
/// 全部导出调用，JS 栈上限设 4MB 留足原生帧余量。
final class JSThreadExecutor: @unchecked Sendable {
    private let condition = NSCondition()
    private var blocks: [() -> Void] = []
    private var stopped = false
    private var thread: Thread?

    func startIfNeeded() {
        condition.lock()
        defer { condition.unlock() }
        guard thread == nil, !stopped else { return }
        let t = Thread { [self] in runLoop() }
        t.stackSize = 8 * 1024 * 1024
        t.name = "meriplay.quickjs"
        t.qualityOfService = .userInitiated
        thread = t
        t.start()
    }

    var isCurrentThread: Bool {
        condition.lock(); defer { condition.unlock() }
        return thread === Thread.current
    }

    /// 入队执行；返回 false 表示执行器已停止、任务未执行。
    /// 旧实现停止后把任务内联到调用线程执行——调用方可能是主线程，
    /// 会在主线程碰已销毁的 JSContext，是闪退嫌疑面，禁止内联。
    @discardableResult
    func async(_ block: @escaping () -> Void) -> Bool {
        startIfNeeded()
        condition.lock()
        if stopped { condition.unlock(); return false }
        blocks.append(block)
        condition.signal()
        condition.unlock()
        return true
    }

    /// 同步执行并等待结果（调用方不在 JS 线程时用；已在 JS 线程直接执行防自死锁）
    func sync<T>(_ block: @escaping () throws -> T) throws -> T {
        if isCurrentThread { return try block() }
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<T, Error>!
        let accepted = async {
            result = Result { try block() }
            semaphore.signal()
        }
        guard accepted else {
            throw SandboxError.scriptFailure("JS 执行线程已停止（上下文已销毁）")
        }
        semaphore.wait()
        return try result.get()
    }

    func stop() {
        condition.lock()
        stopped = true
        condition.broadcast()
        condition.unlock()
    }

    private func runLoop() {
        while true {
            condition.lock()
            while blocks.isEmpty && !stopped { condition.wait() }
            if blocks.isEmpty && stopped { condition.unlock(); return }
            let block = blocks.removeFirst()
            condition.unlock()
            block()
        }
    }
}

/// C 宏不进 Swift 模块，需本地定义（与 quickjs.h 的 #define 保持一致）
private let jsEvalTypeGlobal: Int32 = 0   // JS_EVAL_TYPE_GLOBAL

/// QuickJS-NG C 桥接（S-12 / §8.2 M2-1 已落地）。
///
/// 安全边界（全部在本层强制）：
/// - `JS_SetMemoryLimit`：内存配额（默认 16 MB，超限 → JS 异常）
/// - `JS_SetInterruptHandler`：单次执行超时（默认 8 s，超时 → 执行中断并抛错）
/// - 无 JIT / 无文件 / 无进程（vendored 源码不含 quickjs-libc，能力面天然收窄）
/// - `host.*` 是唯一宿主出口，网络必经 HostBridgeProtocol（域名白名单在过滤层）
///
/// JS 侧契约（两套并存，loadModule 时按导出函数形参名自动判定）：
/// - 真实 GuoApp：`catalogPage(page, category)`→{items,hasMore}、
///   `search(page, query)`→{items,hasMore}、`detail(sourceId)`→{drama,chapters}、
///   `resolveMedia(task)`→{url,referer}；宿主 `host.fetch({url,headers,timeoutMs})`
///   →{status,body}、`host.cacheGet/cacheSet(key,value,ttlMs)`、`host.source`、
///   `host.dramaId(id)`、`host.chapterId(vid,key)`、`host.utf8Decode(s)`。
/// - MeriPlay 存量：`catalogPage(category, page)`→{list,hasMore}、
///   `search(keyword, page)`、`detail(id)`→{id,title,episodes}、
///   `resolveMedia(episodeId)`→{url,headers}；宿主 `host.get/post/getJson`、
///   `host.getLocalStorage/setLocalStorage`。
/// - 两套共用：`host.base64Encode/base64Decode/sha256/log`。
/// JS 上下文状态盒：rt/ctx/锁/destroyed 独立于引擎对象生命周期。
/// destroy() 常由 deinit 触发，异步释放闭包若强引用引擎 self，
/// 会把正在析构的对象「复活」成僵尸，闭包执行时 self 已释放
/// → use-after-free 崩溃（本地测试已复现 segfault）。
/// 故释放闭包只持有状态盒与执行器，绝不持有引擎。
final class JSStateBox: @unchecked Sendable {
    let lock = NSRecursiveLock()
    var rt: OpaquePointer?
    var ctx: OpaquePointer?
    var destroyed = false
    /// 弱引用引擎：C 侧 opaque 指向状态盒而非引擎本身。
    /// 旧实现 opaque = Unmanaged.passUnretained(engine)，而 destroy()
    /// 把 JS_FreeContext/JS_FreeRuntime 异步排队到 JS 线程——引擎对象
    /// 可能先于释放闭包执行而析构，释放期间若 QuickJS 回调 interrupt
    /// handler 或 host 函数，opaque 即成野指针（use-after-free）。
    /// 状态盒被引擎与释放闭包共同持有，活到释放完成；回调经弱引用
    /// 取引擎，引擎已析构时安全返回 nil/抛错。
    weak var engine: QuickJSEngine?
    /// 执行超时 deadline（interrupt handler 在 JS 线程读，evalKeep 写）
    var deadlineNanos: UInt64 = 0
    var callDeadlineNanos: UInt64 = 0

    func isExpired() -> Bool {
        DispatchTime.now().uptimeNanoseconds >= deadlineNanos
    }
}

public final class QuickJSEngine: QuickJSRuntime, JSModuleEngine, VodSearchEngine, @unchecked Sendable {
    public let moduleID: String
    public let limits: SandboxLimits
    /// FongMi 站点 key（蜘蛛方言下用于 originId 前缀与 flag@id 编码；GuoApp 模块为 nil）
    public var siteKey: String?

    /// 执行方言（loadSpider 后切换为 .fongmiSpider，见 FongMiSpiderEngine.swift）
    public internal(set) var dialect: EngineDialect = .guoappAPI

    /// true = 真实 GuoApp 契约（catalogPage(page, category) 等），
    /// false = MeriPlay 存量契约。loadModule 时自动探测。
    public internal(set) var isNativeGuoApp = false

    let jsState = JSStateBox()
    private var rt: OpaquePointer? {
        get { jsState.rt }
        set { jsState.rt = newValue }
    }
    private var ctx: OpaquePointer? {
        get { jsState.ctx }
        set { jsState.ctx = newValue }
    }
    private var bridge: HostBridgeProtocol?
    /// bridge 独立锁：installBridge 可能在主线程调用，绝不能等 JS 执行锁，
    /// 否则 catalogPage 阻塞于 host.fetch 期间启用/切换模块会冻住主线程。
    private let bridgeLock = NSLock()
    /// 已加载模块内容哈希：同内容重复 loadModule 直接返回（幂等），
    /// 避免首页双重 reload 时第二次在主线程等执行锁被 watchdog 杀。
    private let loadedLock = NSLock()
    private var loadedContentHash: String?
    /// 单次导出调用总时长上限（含多次 host.fetch 域名轮换），秒
    var overallCallTimeout: TimeInterval = 90
    private var callDeadlineNanos: UInt64 {
        get { jsState.callDeadlineNanos }
        set { jsState.callDeadlineNanos = newValue }
    }
    let jsExecutor = JSThreadExecutor()
    private var deadlineNanos: UInt64 {
        get { jsState.deadlineNanos }
        set { jsState.deadlineNanos = newValue }
    }
    /// 崩溃面包屑回调（启用/预检路径注入）：每一步前后同步落盘，
    /// 真机闪退后下次启动能指出最后完成到哪一步。
    private let breadcrumbLock = NSLock()
    private var breadcrumbHandler: ((String) -> Void)?
    public func setBreadcrumbHandler(_ handler: ((String) -> Void)?) {
        breadcrumbLock.lock()
        breadcrumbHandler = handler
        breadcrumbLock.unlock()
    }
    func breadcrumb(_ step: String) {
        breadcrumbLock.lock()
        let handler = breadcrumbHandler
        breadcrumbLock.unlock()
        handler?(step)
    }
    /// 递归锁：withContext 持锁期间 JS 回调（host.*）会再次进入（同线程可重入）
    private var stateLock: NSRecursiveLock { jsState.lock }
    private var destroyed: Bool {
        get { jsState.destroyed }
        set { jsState.destroyed = newValue }
    }

    public init(moduleID: String, limits: SandboxLimits = SandboxLimits()) {
        self.moduleID = moduleID
        self.limits = limits
        jsState.engine = self
    }

    deinit { destroy() }

    // MARK: - QuickJSRuntime 协议

    public func evaluate(_ script: String) throws {
        // 线程亲和：JSContext 的全部访问（创建/求值/导出/销毁）只发生在
        // 专用 JS 线程。旧实现 evaluate/loadSpider 在调用线程直接碰 ctx，
        // 与 JS 线程上的导出调用靠递归锁串行——锁能防并发，但 QuickJS 的
        // 栈顶基准、interrupt deadline 都是线程相关状态，跨线程交替执行
        // 是真机崩溃的嫌疑面，统一收敛到 JS 线程。
        try jsExecutor.sync { [self] in
            try withContext { ctx in
                try evalRaw(script, in: ctx)
            }
        }
    }

    public func installBridge(_ bridge: HostBridgeProtocol) {
        bridgeLock.lock()
        self.bridge = bridge
        bridgeLock.unlock()
    }

    private func currentBridge() -> HostBridgeProtocol? {
        bridgeLock.lock()
        defer { bridgeLock.unlock() }
        return bridge
    }

    /// 注入 main.js 并完成 CommonJS 环境（分三段求值，避免转义问题）。
    public func loadModule(mainJS: String, manifestJSON: String) throws {
        let contentHash = SHA256.hex(Data((mainJS + "\u{0}" + manifestJSON).utf8))
        loadedLock.lock()
        let alreadyLoaded = loadedContentHash == contentHash && dialect == .guoappAPI
        loadedLock.unlock()
        if alreadyLoaded { return }
        EngineLog.info("loadModule start module=\(moduleID)")
        breadcrumb("engine.load.start")
        try jsExecutor.sync { [self] in
        try withContext { ctx in
            // host.* 必须先于模块代码注册（模块顶层可能引用）
            breadcrumb("engine.host.register.start")
            installHostObject(in: ctx)
            breadcrumb("engine.host.register.done")
            breadcrumb("engine.eval.bootstrap.start")
            try evalRaw("var module={exports:{}}; var exports=module.exports;", in: ctx)
            breadcrumb("engine.eval.bootstrap.done")
            breadcrumb("engine.eval.main.start")
            try evalRaw(mainJS, in: ctx)
            breadcrumb("engine.eval.main.done")
            breadcrumb("engine.eval.exports.start")
            try evalRaw("globalThis.__exports = module.exports;", in: ctx)
            breadcrumb("engine.eval.exports.done")
            breadcrumb("engine.eval.manifest.start")
            try evalRaw("globalThis.__manifest = JSON.parse(\(jsonLiteral(manifestJSON)));", in: ctx)
            breadcrumb("engine.eval.manifest.done")
            isNativeGuoApp = Self.detectNativeGuoApp(manifestJSON: manifestJSON, ctx: ctx, eval: { try evalKeep($0, in: ctx) })
            breadcrumb("engine.detect.done")
        }
        }
        breadcrumb("engine.load.done")
        EngineLog.info("loadModule done module=\(moduleID) native=\(isNativeGuoApp)")
        loadedLock.lock()
        loadedContentHash = contentHash
        loadedLock.unlock()
    }

    public func destroy() {
        // 线程亲和 + 防执行中释放：只标记 destroyed，真正的
        // JS_FreeContext/JS_FreeRuntime 排队到专用 JS 线程、在当前
        // 在途调用之后执行。旧实现有三条释放路径（调用线程直放、
        // 后台等锁放、JS 线程递归锁 try 成功后执行中途放），
        // 跨线程释放与执行中释放都是真机崩溃嫌疑面。
        loadedLock.lock()
        let already = destroyed
        destroyed = true
        loadedContentHash = nil
        loadedLock.unlock()
        guard !already else { return }
        // 只捕获状态盒与执行器，不捕获 self（deinit 复活僵尸问题，见 JSStateBox）
        let box = jsState
        let executor = jsExecutor
        executor.async {
            box.lock.lock()
            if let ctx = box.ctx { JS_FreeContext(ctx) }
            if let rt = box.rt { JS_FreeRuntime(rt) }
            box.ctx = nil
            box.rt = nil
            box.engine = nil
            box.lock.unlock()
            executor.stop()
        }
    }

    // MARK: - JSModuleEngine 协议（async 外壳 → 私有串行队列同步执行；方言路由见各方法）

    public func categories() async throws -> [MediaCategory] {
        if dialect == .fongmiSpider { return try await spiderCategories() }
        breadcrumb("engine.categories.start")
        let result = try await runOnJSQueue { [self] in
            let object = try callExport("categories()")
            guard let list = object as? [[String: Any]] else {
                throw SandboxError.invalidExport("categories 应返回 [{id, name}]")
            }
            return list.compactMap { entry -> MediaCategory? in
                guard let id = (entry["id"] as? String) ?? (entry["id"] as? NSNumber)?.stringValue,
                      let name = entry["name"] as? String else { return nil }
                return MediaCategory(id: id, name: name)
            }
        }
        breadcrumb("engine.categories.done")
        return result
    }

    public func catalogPage(category: String, page: Int) async throws -> (list: [MediaItem], hasMore: Bool) {
        EngineLog.info("catalogPage module=\(moduleID) category=\(category) page=\(page)")
        if dialect == .fongmiSpider {
            return try await spiderCatalog(tid: category, page: page, extend: "{}")
        }
        breadcrumb("engine.catalog.start")
        let result = try await runOnJSQueue { [self] in
            let call = isNativeGuoApp
                ? "catalogPage(\(page), \(jsonLiteral(category)))"
                : "catalogPage(\(jsonLiteral(category)), \(page))"
            let object = try callExport(call)
            guard let dict = object as? [String: Any] else {
                throw SandboxError.invalidExport("catalogPage 应返回 {items/list, hasMore}")
            }
            let entries = (dict["items"] as? [[String: Any]])
                ?? (dict["list"] as? [[String: Any]]) ?? []
            let list = entries.compactMap { mediaItem(from: $0) }
            let hasMore = (dict["hasMore"] as? Bool) ?? false
            return (list, hasMore)
        }
        breadcrumb("engine.catalog.done")
        return result
    }

    /// drama/item 对象 → MediaItem。真实 GuoApp 的 id 是 host.dramaId 产物，
    /// 原始 id 在 sourceId，detail 必须用它回查，故 originId 优先取 sourceId。
    func mediaItem(from entry: [String: Any]) -> MediaItem? {
        guard let title = entry["title"] as? String, !title.isEmpty else { return nil }
        let originID = (entry["sourceId"] as? String)
            ?? (entry["id"] as? String)
            ?? (entry["id"] as? NSNumber)?.stringValue
        guard let originID else { return nil }
        let cover = (entry["cover"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        let remark = (entry["remark"] as? String) ?? (entry["badge"] as? String)
        let rating = (entry["score"] as? NSNumber)?.doubleValue
            ?? (entry["score"] as? String).flatMap(Double.init)
        return MediaItem(
            sourceId: moduleID, originId: originID, title: title, cover: cover,
            remark: remark,
            year: (entry["year"] as? String) ?? (entry["onlineDate"] as? String),
            rating: rating
        )
    }

    public func detail(id: String) async throws -> MediaDetail {
        if dialect == .fongmiSpider { return try await spiderDetail(id: id) }
        return try await runOnJSQueue { [self] in
            let object = try callExport("detail(\(jsonLiteral(id)))")
            guard let dict = object as? [String: Any] else {
                throw SandboxError.invalidExport("detail 应返回 {drama, chapters} 或 {id, title, episodes}")
            }
            // 真实 GuoApp：{drama, chapters:[{id,title,currentEpisode,videoUrl}]}
            if let drama = dict["drama"] as? [String: Any] {
                guard let item = mediaItem(from: drama) else {
                    throw SandboxError.invalidExport("detail.drama 缺少 title/sourceId")
                }
                let chapters = (dict["chapters"] as? [[String: Any]] ?? []).compactMap { ch -> Episode? in
                    let name = (ch["title"] as? String)
                        ?? (ch["currentEpisode"] as? NSNumber).map { "第\($0.intValue)集" }
                        ?? (ch["currentEpisode"] as? String).map { "第\($0)集" }
                    guard let name else { return nil }
                    // raw 保存整章 JSON，resolveMedia 时组装 task.chapter 还给模块
                    let rawData = (try? JSONSerialization.data(withJSONObject: ch)) ?? Data()
                    let raw = String(data: rawData, encoding: .utf8) ?? ""
                    return Episode(sourceId: moduleID, originId: item.originId,
                                   name: name, lineName: "线路1", raw: raw)
                }
                let desc = (drama["desc"] as? String) ?? (drama["intro"] as? String)
                return MediaDetail(
                    item: item,
                    description: desc,
                    lines: chapters.isEmpty ? [:] : ["线路1": chapters]
                )
            }
            // 存量契约：{id, title, cover, desc, episodes:[{id,name}]}
            guard let title = dict["title"] as? String else {
                throw SandboxError.invalidExport("detail 应返回 {drama, chapters} 或 {id, title, episodes}")
            }
            let originID = (dict["sourceId"] as? String) ?? (dict["id"] as? String) ?? id
            let cover = (dict["cover"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
            let episodes = (dict["episodes"] as? [[String: Any]] ?? []).compactMap { ep -> Episode? in
                guard let name = (ep["name"] as? String) ?? (ep["name"] as? NSNumber)?.stringValue,
                      let eid = (ep["id"] as? String) ?? (ep["id"] as? NSNumber)?.stringValue else { return nil }
                return Episode(sourceId: moduleID, originId: originID, name: name, lineName: "线路1", raw: eid)
            }
            let item = MediaItem(sourceId: moduleID, originId: originID, title: title, cover: cover)
            return MediaDetail(
                item: item,
                description: dict["desc"] as? String,
                lines: episodes.isEmpty ? [:] : ["线路1": episodes]
            )
        }
    }

    public func resolveMedia(episodeID: String) async throws -> MediaSource {
        if dialect == .fongmiSpider {
            let (flag, id) = spiderResolveFlagAndID(episodeID)
            return try await spiderPlayer(flag: flag, episodeID: id)
        }
        return try await runOnJSQueue { [self] in
            let call: String
            if isNativeGuoApp {
                // 真实 GuoApp：resolveMedia(task)，task.chapter 为 detail 的章节对象
                let chapterJSON: String
                if episodeID.hasPrefix("{"),
                   let data = episodeID.data(using: .utf8),
                   (try? JSONSerialization.jsonObject(with: data)) != nil {
                    chapterJSON = episodeID
                } else {
                    chapterJSON = "{\"id\":\(jsonLiteral(episodeID))}"
                }
                call = "resolveMedia({chapter:\(chapterJSON)})"
            } else {
                call = "resolveMedia(\(jsonLiteral(episodeID)))"
            }
            let object = try callExport(call)
            guard let dict = object as? [String: Any],
                  let urlString = dict["url"] as? String,
                  let url = URL(string: urlString) else {
                throw SandboxError.invalidExport("resolveMedia 应返回 {url, referer/headers}")
            }
            var headers = (dict["headers"] as? [String: String]) ?? [:]
            if let referer = dict["referer"] as? String, !referer.isEmpty {
                headers["Referer"] = headers["Referer"] ?? referer
            }
            return MediaSource(
                url: url,
                headers: headers,
                format: .infer(urlString: urlString),
                title: "模块播放"
            )
        }
    }

    /// 统一搜索（VodSearchEngine）：真实 GuoApp `search(page, query)`，
    /// 存量契约 `search(keyword, page)`；
    /// FongMi 蜘蛛走 searchContent(Page) 契约（见 FongMiSpiderEngine.swift）。
    public func search(keyword: String, page: Int) async throws -> [MediaItem] {
        if dialect == .fongmiSpider {
            return try await spiderSearch(keyword: keyword, page: page)
        }
        return try await runOnJSQueue { [self] in
            let call = isNativeGuoApp
                ? "search(\(page), \(jsonLiteral(keyword)))"
                : "search(\(jsonLiteral(keyword)), \(page))"
            guard let obj = try callExportOptional(call),
                  let dict = obj as? [String: Any] else {
                throw SandboxError.notImplemented("该模块未实现搜索")
            }
            let entries = (dict["items"] as? [[String: Any]])
                ?? (dict["list"] as? [[String: Any]]) ?? []
            return entries.compactMap { mediaItem(from: $0) }
        }
    }

    /// 调用 `__exports.<call>`；导出不存在返回 nil（可选能力探测）。
    private func callExportOptional(_ call: String) throws -> Any? {
        // JSValue 的求值/转换/释放在同一个 withContext 内完成，
        // 不跨锁边界 defer 释放（旧写法 defer 里再套 withContext，
        // 释放时机与上下文生命周期耦合，是所有权审计的嫌疑面）。
        let exists = try withContext { ctx -> Bool in
            let result = try evalKeep("typeof __exports.search === 'function'", in: ctx)
            defer { JS_FreeValue(ctx, result) }
            guard let cstr = JS_ToCString(ctx, result) else { return false }
            let flag = String(cString: cstr) == "true"
            JS_FreeCString(ctx, cstr)
            return flag
        }
        guard exists else { return nil }
        return try callExport(call)
    }

    // MARK: - 求值与导出调用

    func runOnJSQueue<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let accepted = jsExecutor.async {
                continuation.resume(with: Result { try body() })
            }
            if !accepted {
                continuation.resume(throwing:
                    SandboxError.scriptFailure("JS 执行线程已停止（上下文已销毁）"))
            }
        }
    }

    func withContext<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        loadedLock.lock()
        let isDestroyed = destroyed
        loadedLock.unlock()
        if isDestroyed { throw SandboxError.scriptFailure("上下文已销毁") }
        if rt == nil || ctx == nil {
            try createRuntime()
        }
        guard let ctx else { throw SandboxError.scriptFailure("上下文创建失败") }
        return try body(ctx)
    }

    private func createRuntime() throws {
        breadcrumb("engine.runtime.create.start")
        let runtime = JS_NewRuntime()
        guard let runtime else { throw SandboxError.scriptFailure("JS_NewRuntime 失败") }
        rt = runtime
        breadcrumb("engine.runtime.create.done")
        JS_SetMemoryLimit(runtime, limits.memoryLimit)
        // 运行时可能在任意线程创建、之后在 jsQueue 上执行：栈顶基准必须随
        // 执行线程更新（见 evalKeep），否则跨线程栈地址差会被误判为栈溢出。
        JS_SetMaxStackSize(runtime, 4 * 1024 * 1024)
        // 中断钩子：检查超时 deadline；opaque 指向状态盒（被引擎与
        // destroy 释放闭包共同持有，活到 JS_FreeRuntime 完成），
        // 不再指向引擎本身，避免引擎先析构时回调踩野指针。
        let opaque = Unmanaged.passUnretained(jsState).toOpaque()
        JS_SetInterruptHandler(runtime, { _, opaque in
            guard let opaque else { return 0 }
            let box = Unmanaged<JSStateBox>.fromOpaque(opaque).takeUnretainedValue()
            return box.isExpired() ? 1 : 0
        }, opaque)

        breadcrumb("engine.context.create.start")
        let context = JS_NewContext(runtime)
        guard let context else {
            JS_FreeRuntime(runtime)
            rt = nil
            throw SandboxError.scriptFailure("JS_NewContext 失败")
        }
        ctx = context
        JS_SetContextOpaque(context, opaque)
        breadcrumb("engine.context.create.done")
    }

    /// 同步求值：设置超时 deadline → JS_Eval → 异常转 Swift Error（结果自动释放）
    func evalRaw(_ script: String, in ctx: OpaquePointer) throws {
        let result = try evalKeep(script, in: ctx)
        JS_FreeValue(ctx, result)
    }

    /// 同步求值（调用方持有返回 JSValue，负责释放）
    func evalKeep(_ script: String, in ctx: OpaquePointer) throws -> JSValue {
        if let rt { JS_UpdateStackTop(rt) }
        deadlineNanos = DispatchTime.now().uptimeNanoseconds
            &+ UInt64(limits.executionTimeout * 1_000_000_000)
        callDeadlineNanos = DispatchTime.now().uptimeNanoseconds
            &+ UInt64(overallCallTimeout * 1_000_000_000)
        let result = script.withCString { cstr -> JSValue in
            JS_Eval(ctx, cstr, strlen(cstr), "<meriplay>", jsEvalTypeGlobal)
        }
        if JS_IsException(result) {
            throw quickjsError(in: ctx)
        }
        return result
    }

    private func quickjsError(in ctx: OpaquePointer) -> Error {
        let exception = JS_GetException(ctx)
        defer { JS_FreeValue(ctx, exception) }
        let message: String
        if let cstr = JS_ToCString(ctx, exception) {
            message = String(cString: cstr)
            JS_FreeCString(ctx, cstr)
        } else {
            message = "(未知异常)"
        }
        return SandboxError.scriptFailure(message)
    }

    /// 调用 `__exports.<call>` 并 JSON 序列化为 Swift 对象
    private func callExport(_ call: String) throws -> Any {
        // 导出缺失应归类为 invalidExport，而不是 JS TypeError
        let name = call.prefix(while: { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" })
        let script = "typeof __exports.\(name) === 'function' ? JSON.stringify(__exports.\(call)) : undefined"
        let json = try withContext { ctx -> String in
            let result = try evalKeep(script, in: ctx)
            defer { JS_FreeValue(ctx, result) }
            guard let cstr = JS_ToCString(ctx, result) else {
                throw SandboxError.invalidExport("导出函数返回非对象（JSON.stringify 失败）")
            }
            let text = String(cString: cstr)
            JS_FreeCString(ctx, cstr)
            return text
        }
        guard json != "undefined", json != "null", let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            throw SandboxError.invalidExport("导出函数返回 undefined 或非法 JSON")
        }
        return object
    }

    /// 字符串 → JS 字符串字面量（带引号转义）
    func jsonLiteral(_ text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return "\"\(escaped)\""
    }

    /// 判定模块契约：manifest 带 runtime:"js" 或导出函数形参名符合真实
    /// GuoApp（catalogPage(page,…)/search(page,…)/resolveMedia(task)）即为真实契约。
    static func detectNativeGuoApp(manifestJSON: String, ctx: OpaquePointer,
                                   eval: (String) throws -> JSValue) -> Bool {
        if let data = manifestJSON.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           (obj["runtime"] as? String) == "js" {
            return true
        }
        let probe = #"""
        (function(){
          function firstParam(fn){
            if (typeof fn !== 'function') return '';
            var m = String(fn).match(/^[^(]*\(\s*([A-Za-z_$][A-Za-z0-9_$]*)/);
            return m ? m[1] : '';
          }
          return [firstParam(__exports.catalogPage), firstParam(__exports.search),
                  firstParam(__exports.resolveMedia)].join(',');
        })()
        """#
        guard let result = try? eval(probe) else { return false }
        defer { JS_FreeValue(ctx, result) }
        guard let cstr = JS_ToCString(ctx, result) else { return false }
        let params = String(cString: cstr).split(separator: ",").map(String.init)
        JS_FreeCString(ctx, cstr)
        let nativeNames: Set<String> = ["page", "pg", "task"]
        return params.contains { nativeNames.contains($0) }
    }

    // MARK: - host.* 对象（C 回调 → 经 ctx opaque 取回 engine）

    func installHostObject(in ctx: OpaquePointer) {
        let global = JS_GetGlobalObject(ctx)
        defer { JS_FreeValue(ctx, global) }

        // 注意：JS_SetPropertyStr 转移 value 所有权，host 不可再 Free
        let host = JS_NewObject(ctx)

        func register(_ name: String, _ argc: Int32, _ fn: @convention(c) (OpaquePointer?, JSValue, Int32, UnsafeMutablePointer<JSValue>?) -> JSValue) {
            JS_SetPropertyStr(ctx, host, name, JS_NewCFunction(ctx, fn, name, argc))
        }

        register("log", 1) { ctx, _, argc, argv in
            guard let engine = QuickJSEngine.engine(ctx), let ctx, argc > 0, let argv else { return QuickJSEngine.throwString(ctx, "host.log 参数错误") }
            engine.hostLog(ctx, argv[0])
            return meri_js_undefined()
        }
        // get(url[, headers])：可选请求头（drpy req(url, {headers}) 依赖）
        register("get", 2) { ctx, _, argc, argv in
            guard let engine = QuickJSEngine.engine(ctx), let ctx, argc > 0, let argv else { return QuickJSEngine.throwString(ctx, "host.get 参数错误") }
            return engine.hostFetch(ctx, url: argv[0], body: nil, headers: argc > 1 ? argv[1] : nil)
        }
        register("post", 2) { ctx, _, argc, argv in
            guard let engine = QuickJSEngine.engine(ctx), let ctx, argc > 1, let argv else { return QuickJSEngine.throwString(ctx, "host.post 参数错误") }
            return engine.hostFetch(ctx, url: argv[0], body: argv[1], headers: argc > 2 ? argv[2] : nil)
        }
        register("getJson", 1) { ctx, _, argc, argv in
            guard let engine = QuickJSEngine.engine(ctx), let ctx, argc > 0, let argv else { return QuickJSEngine.throwString(ctx, "host.getJson 参数错误") }
            return engine.hostGetJSON(ctx, url: argv[0])
        }
        register("getLocalStorage", 1) { ctx, _, argc, argv in
            guard let engine = QuickJSEngine.engine(ctx), let ctx, argc > 0, let argv else { return QuickJSEngine.throwString(ctx, "参数错误") }
            return engine.hostStorageGet(ctx, argv[0])
        }
        register("setLocalStorage", 2) { ctx, _, argc, argv in
            guard let engine = QuickJSEngine.engine(ctx), let ctx, argc > 1, let argv else { return QuickJSEngine.throwString(ctx, "参数错误") }
            return engine.hostStorageSet(ctx, argv[0], argv[1])
        }
        register("base64Encode", 1) { ctx, _, argc, argv in
            guard let engine = QuickJSEngine.engine(ctx), let ctx, argc > 0, let argv else { return QuickJSEngine.throwString(ctx, "参数错误") }
            return engine.hostBase64Encode(ctx, argv[0])
        }
        register("base64Decode", 1) { ctx, _, argc, argv in
            guard let engine = QuickJSEngine.engine(ctx), let ctx, argc > 0, let argv else { return QuickJSEngine.throwString(ctx, "参数错误") }
            return engine.hostBase64Decode(ctx, argv[0])
        }
        register("sha256", 1) { ctx, _, argc, argv in
            guard let engine = QuickJSEngine.engine(ctx), let ctx, argc > 0, let argv else { return QuickJSEngine.throwString(ctx, "参数错误") }
            return engine.hostSHA256(ctx, argv[0])
        }

        // 真实 GuoApp 宿主 API
        register("fetch", 1) { ctx, _, argc, argv in
            guard let engine = QuickJSEngine.engine(ctx), let ctx, argc > 0, let argv else { return QuickJSEngine.throwString(ctx, "host.fetch 参数错误") }
            return engine.hostFetchObject(ctx, argv[0])
        }
        register("cacheGet", 1) { ctx, _, argc, argv in
            guard let engine = QuickJSEngine.engine(ctx), let ctx, argc > 0, let argv else { return QuickJSEngine.throwString(ctx, "参数错误") }
            return engine.hostCacheGet(ctx, argv[0])
        }
        register("cacheSet", 3) { ctx, _, argc, argv in
            guard let engine = QuickJSEngine.engine(ctx), let ctx, argc > 1, let argv else { return QuickJSEngine.throwString(ctx, "参数错误") }
            return engine.hostCacheSet(ctx, argv[0], argv[1], argc > 2 ? argv[2] : nil)
        }
        register("dramaId", 1) { ctx, _, argc, argv in
            guard let engine = QuickJSEngine.engine(ctx), let ctx, argc > 0, let argv else { return QuickJSEngine.throwString(ctx, "参数错误") }
            return engine.hostPrefixedID(ctx, argv[0])
        }
        register("chapterId", 2) { ctx, _, argc, argv in
            guard let engine = QuickJSEngine.engine(ctx), let ctx, argc > 1, let argv else { return QuickJSEngine.throwString(ctx, "参数错误") }
            return engine.hostChapterID(ctx, argv[0], argv[1])
        }
        register("utf8Decode", 1) { ctx, _, argc, argv in
            guard let engine = QuickJSEngine.engine(ctx), let ctx, argc > 0, let argv else { return QuickJSEngine.throwString(ctx, "参数错误") }
            return engine.hostUTF8Decode(ctx, argv[0])
        }
        // host.source：模块标识字符串（真实 GuoApp 在 drama/chapter 里回填）
        _ = moduleID.withCString { cstr in
            JS_SetPropertyStr(ctx, host, "source", JS_NewString(ctx, cstr))
        }

        JS_SetPropertyStr(ctx, global, "host", host)
    }

    static func engine(_ ctx: OpaquePointer?) -> QuickJSEngine? {
        guard let ctx, let opaque = JS_GetContextOpaque(ctx) else { return nil }
        // opaque 是状态盒；引擎经弱引用取，已析构则返回 nil，
        // host 回调随即抛错而不是踩野指针。
        return Unmanaged<JSStateBox>.fromOpaque(opaque).takeUnretainedValue().engine
    }

    static func throwString(_ ctx: OpaquePointer?, _ message: String) -> JSValue {
        guard let ctx else { return meri_js_exception() }
        return message.withCString { cstr in
            JS_Throw(ctx, JS_NewString(ctx, cstr))
        }
    }

    // MARK: - host.* 各能力实现（在 jsQueue 上同步执行）

    private func cString(_ value: JSValue, in ctx: OpaquePointer) -> String? {
        guard let cstr = JS_ToCString(ctx, value) else { return nil }
        let s = String(cString: cstr)
        JS_FreeCString(ctx, cstr)
        return s
    }

    private func hostLog(_ ctx: OpaquePointer, _ value: JSValue) {
        guard let text = cString(value, in: ctx) else { return }
        let bridge = currentBridge()
        bridge?.log(text)
    }

    /// host.get / host.post：同步阻塞网络（JS 单线程 + 私有队列，可安全阻塞）
    private func hostFetch(_ ctx: OpaquePointer, url: JSValue, body: JSValue?, headers: JSValue?) -> JSValue {
        guard let urlString = cString(url, in: ctx),
              let requestURL = URL(string: urlString) else {
            return QuickJSEngine.throwString(ctx, "host.get: URL 非法")
        }
        let bridge = currentBridge()
        guard let bridge else { return QuickJSEngine.throwString(ctx, "host.get: 桥接未安装") }

        var bodyData: Data?
        let requestMethod = body == nil ? "GET" : "POST"
        if let bodyValue = body {
            if JS_IsString(bodyValue), let text = cString(bodyValue, in: ctx) {
                bodyData = Data(text.utf8)
            }
        }
        var headerMap: [String: String] = [:]
        if let headers, JS_IsObject(headers) {
            // 用 JS_JSONStringify 转出对象再解析，避免手写属性遍历
            let stringified = JS_JSONStringify(ctx, headers, meri_js_undefined(), meri_js_undefined())
            if let json = cString(stringified, in: ctx) {
                if let dict = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: String] {
                    headerMap = dict
                }
            }
            JS_FreeValue(ctx, stringified)
        }

        // 结果经线程安全容器传递：超时返回后后台任务仍可能完成，避免捕获
        // 栈上可变局部变量造成数据竞争或 Swift 6 并发检查报错。
        final class FetchResultBox: @unchecked Sendable {
            private let lock = NSLock()
            private var data: Data?
            private var error: Error?
            func set(data: Data?, error: Error?) {
                lock.lock()
                self.data = data
                self.error = error
                lock.unlock()
            }
            func get() -> (Data?, Error?) {
                lock.lock()
                defer { lock.unlock() }
                return (data, error)
            }
        }
        let box = FetchResultBox()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                let data = try await bridge.fetch(
                    url: requestURL,
                    method: requestMethod,
                    headers: headerMap,
                    body: bodyData
                )
                box.set(data: data, error: nil)
            } catch {
                box.set(data: nil, error: error)
            }
            semaphore.signal()
        }
        // 同步等待（JS 线程可阻塞；白名单拦截会立即抛错返回）。
        // 等待时长不计入 JS 执行超时（域名轮换多次 fetch 不应被 8s 误杀），
        // 但受单次调用总上限约束，超限明确报错而不是无限挂起。
        let waitStart = DispatchTime.now().uptimeNanoseconds
        let overallRemaining = callDeadlineNanos > waitStart
            ? Double(callDeadlineNanos - waitStart) / 1_000_000_000 : 0
        let waitResult = semaphore.wait(timeout: .now() + min(30, max(overallRemaining, 0.1)))
        deadlineNanos &+= DispatchTime.now().uptimeNanoseconds &- waitStart
        if waitResult == .timedOut {
            return QuickJSEngine.throwString(ctx, "host.get: 请求超时")
        }
        let (resultData, fetchError) = box.get()
        if let fetchError {
            return QuickJSEngine.throwString(ctx, "host.get: \(fetchError.localizedDescription)")
        }
        guard let data = resultData, let text = String(data: data, encoding: .utf8) else {
            return QuickJSEngine.throwString(ctx, "host.get: 响应非 UTF-8 文本")
        }
        return text.withCString { cstr in
            JS_NewString(ctx, cstr)
        }
    }

    private func hostGetJSON(_ ctx: OpaquePointer, url: JSValue) -> JSValue {
        let text = hostFetch(ctx, url: url, body: nil, headers: nil)
        if JS_IsException(text) { return text }
        guard let json = cString(text, in: ctx) else {
            return QuickJSEngine.throwString(ctx, "host.getJson: 响应非法")
        }
        JS_FreeValue(ctx, text)
        return json.withCString { cstr in
            let parsed = JS_ParseJSON(ctx, cstr, Int(strlen(cstr)), "<host.getJson>")
            return parsed
        }
    }

    private func hostStorageGet(_ ctx: OpaquePointer, _ key: JSValue) -> JSValue {
        guard let keyText = cString(key, in: ctx) else { return meri_js_undefined() }
        let bridge = currentBridge()
        guard let bridge, let value = bridge.localStorageGet(key: keyText) else { return meri_js_undefined() }
        return value.withCString { cstr in JS_NewString(ctx, cstr) }
    }

    private func hostStorageSet(_ ctx: OpaquePointer, _ key: JSValue, _ value: JSValue) -> JSValue {
        guard let keyText = cString(key, in: ctx),
              let valueText = cString(value, in: ctx) else {
            return QuickJSEngine.throwString(ctx, "host.setLocalStorage 参数错误")
        }
        currentBridge()?.localStorageSet(key: keyText, value: valueText)
        return meri_js_undefined()
    }

    /// host.fetch({url, method?, headers?, body?, timeoutMs?}) → {status, body, headers}
    /// 网络仍经 bridge 白名单；失败抛带 status/body 的 Error 对象（模块以 e.status 判读）。
    private func hostFetchObject(_ ctx: OpaquePointer, _ options: JSValue) -> JSValue {
        guard JS_IsObject(options) else {
            return QuickJSEngine.throwString(ctx, "host.fetch: 参数应为 {url, headers}")
        }
        let stringified = JS_JSONStringify(ctx, options, meri_js_undefined(), meri_js_undefined())
        let json = cString(stringified, in: ctx)
        JS_FreeValue(ctx, stringified)
        guard let json,
              let opts = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              let urlString = opts["url"] as? String,
              let requestURL = URL(string: urlString) else {
            return QuickJSEngine.throwString(ctx, "host.fetch: url 非法")
        }
        let bridge = currentBridge()
        guard let bridge else { return QuickJSEngine.throwString(ctx, "host.fetch: 桥接未安装") }
        let method = ((opts["method"] as? String) ?? "GET").uppercased()
        let headerMap = (opts["headers"] as? [String: String]) ?? [:]
        let bodyData = (opts["body"] as? String).map { Data($0.utf8) }
        let timeoutMs = (opts["timeoutMs"] as? NSNumber)?.doubleValue ?? 30_000

        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            var status = 0
            var headers: [String: String] = [:]
            var data: Data?
            var error: Error?
            func set(status: Int, headers: [String: String], data: Data?, error: Error?) {
                lock.lock()
                self.status = status; self.headers = headers
                self.data = data; self.error = error
                lock.unlock()
            }
            func get() -> (Int, [String: String], Data?, Error?) {
                lock.lock(); defer { lock.unlock() }
                return (status, headers, data, error)
            }
        }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                let resp = try await bridge.fetchResponse(
                    url: requestURL, method: method, headers: headerMap, body: bodyData)
                box.set(status: resp.status, headers: resp.headers, data: resp.data, error: nil)
            } catch {
                box.set(status: 0, headers: [:], data: nil, error: error)
            }
            semaphore.signal()
        }
        let waitStart = DispatchTime.now().uptimeNanoseconds
        let overallRemaining = callDeadlineNanos > waitStart
            ? Double(callDeadlineNanos - waitStart) / 1_000_000_000 : 0
        let waitSeconds = min(max(timeoutMs / 1000, 1), 60, max(overallRemaining, 0.1))
        let timedOut = semaphore.wait(timeout: .now() + waitSeconds) == .timedOut
        // 网络等待不计入 JS 执行超时；总时长由 overallCallTimeout 兜底
        deadlineNanos &+= DispatchTime.now().uptimeNanoseconds &- waitStart
        if timedOut {
            return QuickJSEngine.throwErrorObject(ctx, message: "host.fetch: 请求超时", status: 0, body: "")
        }
        let (status, headers, data, error) = box.get()
        if let error {
            return QuickJSEngine.throwErrorObject(
                ctx, message: "host.fetch: \(error.localizedDescription)", status: status, body: "")
        }
        let body = data.flatMap { String(data: $0, encoding: .utf8) }
            ?? data.flatMap { String(data: $0, encoding: .isoLatin1) } ?? ""
        let payload: [String: Any] = ["status": status, "body": body, "headers": headers]
        guard let payloadData = try? JSONSerialization.data(withJSONObject: payload),
              let payloadJSON = String(data: payloadData, encoding: .utf8) else {
            return QuickJSEngine.throwString(ctx, "host.fetch: 响应序列化失败")
        }
        return payloadJSON.withCString { cstr in
            JS_ParseJSON(ctx, cstr, Int(strlen(cstr)), "<host.fetch>")
        }
    }

    static func throwErrorObject(_ ctx: OpaquePointer, message: String, status: Int, body: String) -> JSValue {
        let error = JS_NewError(ctx)
        _ = message.withCString { JS_SetPropertyStr(ctx, error, "message", JS_NewString(ctx, $0)) }
        JS_SetPropertyStr(ctx, error, "status", JS_NewInt32(ctx, Int32(status)))
        _ = body.withCString { JS_SetPropertyStr(ctx, error, "body", JS_NewString(ctx, $0)) }
        return JS_Throw(ctx, error)
    }

    private func hostCacheGet(_ ctx: OpaquePointer, _ key: JSValue) -> JSValue {
        guard let keyText = cString(key, in: ctx) else { return meri_js_undefined() }
        let bridge = currentBridge()
        guard let bridge, let data = bridge.cacheGet(key: keyText),
              let value = String(data: data, encoding: .utf8) else { return meri_js_undefined() }
        return value.withCString { cstr in JS_NewString(ctx, cstr) }
    }

    private func hostCacheSet(_ ctx: OpaquePointer, _ key: JSValue, _ value: JSValue, _ ttlMs: JSValue?) -> JSValue {
        guard let keyText = cString(key, in: ctx) else {
            return QuickJSEngine.throwString(ctx, "host.cacheSet 参数错误")
        }
        // 真实模块以 cacheSet(key, null, 0) 清除缓存；null 不能存成字符串 "null"
        //（否则 cacheGet 返回真值字符串，反爬/域名缓存逻辑全乱）。
        if meri_js_is_null_or_undefined(value) != 0 {
            currentBridge()?.cacheSet(key: keyText, value: Data(), ttl: 0)
            return meri_js_undefined()
        }
        guard let valueText = cString(value, in: ctx) else {
            return QuickJSEngine.throwString(ctx, "host.cacheSet 参数错误")
        }
        var ttl: TimeInterval = 3600
        if let ttlMs, JS_IsNumber(ttlMs) {
            var ms: Double = 0
            if JS_ToFloat64(ctx, &ms, ttlMs) == 0, ms > 0 { ttl = ms / 1000 }
        }
        currentBridge()?.cacheSet(key: keyText, value: Data(valueText.utf8), ttl: ttl)
        return meri_js_undefined()
    }

    private func hostPrefixedID(_ ctx: OpaquePointer, _ value: JSValue) -> JSValue {
        guard let text = cString(value, in: ctx) else { return QuickJSEngine.throwString(ctx, "dramaId 参数错误") }
        let full = "\(moduleID)::\(text)"
        return full.withCString { cstr in JS_NewString(ctx, cstr) }
    }

    private func hostChapterID(_ ctx: OpaquePointer, _ vid: JSValue, _ key: JSValue) -> JSValue {
        guard let vidText = cString(vid, in: ctx),
              let keyText = cString(key, in: ctx) else {
            return QuickJSEngine.throwString(ctx, "chapterId 参数错误")
        }
        let full = "\(vidText):\(keyText)"
        return full.withCString { cstr in JS_NewString(ctx, cstr) }
    }

    /// host.utf8Decode(s)：把 latin1 字节串还原为 UTF-8 文本（配合 base64Decode）。
    private func hostUTF8Decode(_ ctx: OpaquePointer, _ value: JSValue) -> JSValue {
        guard let text = cString(value, in: ctx) else { return QuickJSEngine.throwString(ctx, "utf8Decode 参数错误") }
        let bytes = text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }
        let decoded = String(data: Data(bytes), encoding: .utf8) ?? text
        return decoded.withCString { cstr in JS_NewString(ctx, cstr) }
    }

    private func hostBase64Encode(_ ctx: OpaquePointer, _ value: JSValue) -> JSValue {
        guard let text = cString(value, in: ctx) else { return QuickJSEngine.throwString(ctx, "base64Encode 参数错误") }
        let encoded = Data(text.utf8).base64EncodedString()
        return encoded.withCString { cstr in JS_NewString(ctx, cstr) }
    }

    private func hostBase64Decode(_ ctx: OpaquePointer, _ value: JSValue) -> JSValue {
        guard let text = cString(value, in: ctx) else { return QuickJSEngine.throwString(ctx, "base64Decode 参数错误") }
        guard let data = Data(base64Encoded: text) else {
            return QuickJSEngine.throwString(ctx, "base64Decode: 非法 Base64")
        }
        // 非 UTF-8 字节以 latin1 串返回，模块可用 host.utf8Decode 还原
        let decoded = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1) ?? ""
        return decoded.withCString { cstr in JS_NewString(ctx, cstr) }
    }

    private func hostSHA256(_ ctx: OpaquePointer, _ value: JSValue) -> JSValue {
        guard let text = cString(value, in: ctx) else { return QuickJSEngine.throwString(ctx, "sha256 参数错误") }
        let hex = SHA256.hex(Data(text.utf8))
        return hex.withCString { cstr in JS_NewString(ctx, cstr) }
    }
}
