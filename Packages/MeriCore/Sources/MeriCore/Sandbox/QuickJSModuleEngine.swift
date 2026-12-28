import CQuickJS
import Foundation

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
/// JS 侧契约（GuoApp api 2 同步版）：
/// - CommonJS：`module.exports` 暴露 categories / catalogPage / detail / resolveMedia
/// - `host.get(url)` `host.post(url, body, headers?)` → 字符串
/// - `host.getJson(url)` → 对象（白名单内 JSON 响应）
/// - `host.getLocalStorage(key)` / `host.setLocalStorage(key, value)`
/// - `host.base64Encode(s)` `host.base64Decode(s)` `host.sha256(s)` `host.log(s)`
public final class QuickJSEngine: QuickJSRuntime, JSModuleEngine, VodSearchEngine, @unchecked Sendable {
    public let moduleID: String
    public let limits: SandboxLimits
    /// FongMi 站点 key（蜘蛛方言下用于 originId 前缀与 flag@id 编码；GuoApp 模块为 nil）
    public var siteKey: String?

    /// 执行方言（loadSpider 后切换为 .fongmiSpider，见 FongMiSpiderEngine.swift）
    public internal(set) var dialect: EngineDialect = .guoappAPI

    private var rt: OpaquePointer?
    private var ctx: OpaquePointer?
    private var bridge: HostBridgeProtocol?
    private let jsQueue = DispatchQueue(label: "meriplay.quickjs.\(UUID().uuidString)")
    private var deadlineNanos: UInt64 = 0
    /// 递归锁：withContext 持锁期间 JS 回调（host.*）会再次进入（同线程可重入）
    private let stateLock = NSRecursiveLock()
    private var destroyed = false

    public init(moduleID: String, limits: SandboxLimits = SandboxLimits()) {
        self.moduleID = moduleID
        self.limits = limits
    }

    deinit { destroy() }

    // MARK: - QuickJSRuntime 协议

    public func evaluate(_ script: String) throws {
        try withContext { ctx in
            try evalRaw(script, in: ctx)
        }
    }

    public func installBridge(_ bridge: HostBridgeProtocol) {
        stateLock.lock()
        self.bridge = bridge
        stateLock.unlock()
    }

    /// 注入 main.js 并完成 CommonJS 环境（分三段求值，避免转义问题）。
    public func loadModule(mainJS: String, manifestJSON: String) throws {
        try withContext { ctx in
            // host.* 必须先于模块代码注册（模块顶层可能引用）
            installHostObject(in: ctx)
            try evalRaw("var module={exports:{}}; var exports=module.exports;", in: ctx)
            try evalRaw(mainJS, in: ctx)
            try evalRaw("globalThis.__exports = module.exports;", in: ctx)
            try evalRaw("globalThis.__manifest = JSON.parse(\(jsonLiteral(manifestJSON)));", in: ctx)
        }
    }

    public func destroy() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !destroyed else { return }
        destroyed = true
        if let ctx { JS_FreeContext(ctx) }
        if let rt { JS_FreeRuntime(rt) }
        ctx = nil
        rt = nil
    }

    // MARK: - JSModuleEngine 协议（async 外壳 → 私有串行队列同步执行；方言路由见各方法）

    public func categories() async throws -> [MediaCategory] {
        if dialect == .fongmiSpider { return try await spiderCategories() }
        return try await runOnJSQueue { [self] in
            let object = try callExport("categories()")
            guard let list = object as? [[String: Any]] else {
                throw SandboxError.invalidExport("categories 应返回 [{id, name}]")
            }
            return list.compactMap { entry -> MediaCategory? in
                guard let id = entry["id"] as? String,
                      let name = entry["name"] as? String else { return nil }
                return MediaCategory(id: id, name: name)
            }
        }
    }

    public func catalogPage(category: String, page: Int) async throws -> (list: [MediaItem], hasMore: Bool) {
        if dialect == .fongmiSpider {
            return try await spiderCatalog(tid: category, page: page, extend: "{}")
        }
        return try await runOnJSQueue { [self] in
            let call = "catalogPage(\(jsonLiteral(category)), \(page))"
            let object = try callExport(call)
            guard let dict = object as? [String: Any] else {
                throw SandboxError.invalidExport("catalogPage 应返回 {list, hasMore}")
            }
            let list = (dict["list"] as? [[String: Any]] ?? []).compactMap { entry -> MediaItem? in
                guard let title = entry["title"] as? String,
                      let id = (entry["id"] as? String) ?? (entry["id"] as? NSNumber)?.stringValue else { return nil }
                let cover = (entry["cover"] as? String).flatMap(URL.init(string:))
                return MediaItem(
                    sourceId: moduleID, originId: id, title: title, cover: cover,
                    remark: entry["remark"] as? String
                )
            }
            let hasMore = (dict["hasMore"] as? Bool) ?? false
            return (list, hasMore)
        }
    }

    public func detail(id: String) async throws -> MediaDetail {
        if dialect == .fongmiSpider { return try await spiderDetail(id: id) }
        return try await runOnJSQueue { [self] in
            let object = try callExport("detail(\(jsonLiteral(id)))")
            guard let dict = object as? [String: Any],
                  let title = dict["title"] as? String else {
                throw SandboxError.invalidExport("detail 应返回 {id, title, episodes:[{id,name}]}")
            }
            let originID = (dict["id"] as? String) ?? id
            let cover = (dict["cover"] as? String).flatMap { URL(string: $0) }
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
            let object = try callExport("resolveMedia(\(jsonLiteral(episodeID)))")
            guard let dict = object as? [String: Any],
                  let urlString = dict["url"] as? String,
                  let url = URL(string: urlString) else {
                throw SandboxError.invalidExport("resolveMedia 应返回 {url, headers?}")
            }
            let headers = (dict["headers"] as? [String: String]) ?? [:]
            return MediaSource(
                url: url,
                headers: headers,
                format: .infer(urlString: urlString),
                title: "模块播放"
            )
        }
    }

    /// 统一搜索（VodSearchEngine）：GuoApp 模块导出 `search(keyword, page)`；
    /// FongMi 蜘蛛走 searchContent(Page) 契约（见 FongMiSpiderEngine.swift）。
    public func search(keyword: String, page: Int) async throws -> [MediaItem] {
        if dialect == .fongmiSpider {
            return try await spiderSearch(keyword: keyword, page: page)
        }
        return try await runOnJSQueue { [self] in
            guard let obj = try callExportOptional("search(\(jsonLiteral(keyword)), \(page))"),
                  let dict = obj as? [String: Any] else {
                throw SandboxError.notImplemented("该模块未实现搜索")
            }
            let list = (dict["list"] as? [[String: Any]] ?? []).compactMap { entry -> MediaItem? in
                guard let title = entry["title"] as? String,
                      let id = (entry["id"] as? String) ?? (entry["id"] as? NSNumber)?.stringValue else { return nil }
                let cover = (entry["cover"] as? String).flatMap(URL.init(string:))
                return MediaItem(sourceId: moduleID, originId: id, title: title, cover: cover,
                                 remark: entry["remark"] as? String)
            }
            return list
        }
    }

    /// 调用 `__exports.<call>`；导出不存在返回 nil（可选能力探测）。
    private func callExportOptional(_ call: String) throws -> Any? {
        let exists = try withContext { ctx -> Bool in
            let result = try evalKeep("typeof __exports.search === 'function'", in: ctx)
            defer { _ = try? withContext { JS_FreeValue($0, result) } }
            guard let cstr = try withContext({ JS_ToCString($0, result) }) else { return false }
            let flag = String(cString: cstr) == "true"
            try? withContext { JS_FreeCString($0, cstr) }
            return flag
        }
        guard exists else { return nil }
        return try callExport(call)
    }

    // MARK: - 求值与导出调用

    func runOnJSQueue<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            jsQueue.async {
                continuation.resume(with: Result { try body() })
            }
        }
    }

    func withContext<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        if destroyed { throw SandboxError.scriptFailure("上下文已销毁") }
        if rt == nil || ctx == nil {
            try createRuntime()
        }
        guard let ctx else { throw SandboxError.scriptFailure("上下文创建失败") }
        return try body(ctx)
    }

    private func createRuntime() throws {
        let runtime = JS_NewRuntime()
        guard let runtime else { throw SandboxError.scriptFailure("JS_NewRuntime 失败") }
        rt = runtime
        JS_SetMemoryLimit(runtime, limits.memoryLimit)
        // 运行时可能在任意线程创建、之后在 jsQueue 上执行：栈顶基准必须随
        // 执行线程更新（见 evalKeep），否则跨线程栈地址差会被误判为栈溢出。
        JS_SetMaxStackSize(runtime, 1024 * 1024)
        // 中断钩子：检查超时deadline；opaque = engine 指针
        let opaque = Unmanaged.passUnretained(self).toOpaque()
        JS_SetInterruptHandler(runtime, { _, opaque in
            guard let opaque else { return 0 }
            let engine = Unmanaged<QuickJSEngine>.fromOpaque(opaque).takeUnretainedValue()
            return engine.isExpired() ? 1 : 0
        }, opaque)

        let context = JS_NewContext(runtime)
        guard let context else {
            JS_FreeRuntime(runtime)
            rt = nil
            throw SandboxError.scriptFailure("JS_NewContext 失败")
        }
        ctx = context
        JS_SetContextOpaque(context, opaque)
    }

    private func isExpired() -> Bool {
        DispatchTime.now().uptimeNanoseconds >= deadlineNanos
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
        let result = try withContext { ctx in
            try evalKeep(script, in: ctx)
        }
        defer { _ = try? withContext { JS_FreeValue($0, result) } }
        guard let cstr = try withContext({ JS_ToCString($0, result) }) else {
            throw SandboxError.invalidExport("导出函数返回非对象（JSON.stringify 失败）")
        }
        let json = String(cString: cstr)
        try? withContext { JS_FreeCString($0, cstr) }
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

        JS_SetPropertyStr(ctx, global, "host", host)
    }

    static func engine(_ ctx: OpaquePointer?) -> QuickJSEngine? {
        guard let ctx, let opaque = JS_GetContextOpaque(ctx) else { return nil }
        return Unmanaged<QuickJSEngine>.fromOpaque(opaque).takeUnretainedValue()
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
        stateLock.lock()
        let bridge = self.bridge
        stateLock.unlock()
        bridge?.log(text)
    }

    /// host.get / host.post：同步阻塞网络（JS 单线程 + 私有队列，可安全阻塞）
    private func hostFetch(_ ctx: OpaquePointer, url: JSValue, body: JSValue?, headers: JSValue?) -> JSValue {
        guard let urlString = cString(url, in: ctx),
              let requestURL = URL(string: urlString) else {
            return QuickJSEngine.throwString(ctx, "host.get: URL 非法")
        }
        stateLock.lock()
        let bridge = self.bridge
        stateLock.unlock()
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
        // 同步等待（JS 线程可阻塞；白名单拦截会立即抛错返回）
        let waitResult = semaphore.wait(timeout: .now() + 30)
        if waitResult == .timedOut {
            return QuickJSEngine.throwString(ctx, "host.get: 请求超时（30s）")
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
        stateLock.lock()
        let bridge = self.bridge
        stateLock.unlock()
        guard let bridge, let value = bridge.localStorageGet(key: keyText) else { return meri_js_undefined() }
        return value.withCString { cstr in JS_NewString(ctx, cstr) }
    }

    private func hostStorageSet(_ ctx: OpaquePointer, _ key: JSValue, _ value: JSValue) -> JSValue {
        guard let keyText = cString(key, in: ctx),
              let valueText = cString(value, in: ctx) else {
            return QuickJSEngine.throwString(ctx, "host.setLocalStorage 参数错误")
        }
        stateLock.lock()
        let bridge = self.bridge
        stateLock.unlock()
        bridge?.localStorageSet(key: keyText, value: valueText)
        return meri_js_undefined()
    }

    private func hostBase64Encode(_ ctx: OpaquePointer, _ value: JSValue) -> JSValue {
        guard let text = cString(value, in: ctx) else { return QuickJSEngine.throwString(ctx, "base64Encode 参数错误") }
        let encoded = Data(text.utf8).base64EncodedString()
        return encoded.withCString { cstr in JS_NewString(ctx, cstr) }
    }

    private func hostBase64Decode(_ ctx: OpaquePointer, _ value: JSValue) -> JSValue {
        guard let text = cString(value, in: ctx) else { return QuickJSEngine.throwString(ctx, "base64Decode 参数错误") }
        guard let data = Data(base64Encoded: text), let decoded = String(data: data, encoding: .utf8) else {
            return QuickJSEngine.throwString(ctx, "base64Decode: 非法 Base64")
        }
        return decoded.withCString { cstr in JS_NewString(ctx, cstr) }
    }

    private func hostSHA256(_ ctx: OpaquePointer, _ value: JSValue) -> JSValue {
        guard let text = cString(value, in: ctx) else { return QuickJSEngine.throwString(ctx, "sha256 参数错误") }
        let hex = SHA256.hex(Data(text.utf8))
        return hex.withCString { cstr in JS_NewString(ctx, cstr) }
    }
}
