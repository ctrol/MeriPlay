import Foundation

/// 纯配置模块的原生执行引擎（§3.2 声明式降级路径）。
/// 支持 JSON API 型 entry（categories/catalog/detail/play URL 模板）+ mapping.fields 字段映射；
/// HTML 选择器解析（selectors）由 M2 的 QuickJS 沙箱路径承担，此处如实抛 notImplemented，
/// 导入预检会据此标注「需适配发版」而不是静默失败。
public final class NativeDeclaredEngine: JSModuleEngine, @unchecked Sendable {
    public let module: SourceModule
    public let manifest: GuoAppManifest
    public let network: WhitelistNetworkClient
    let whitelist: HostsWhitelist
    let bridge: DefaultHostBridge

    public init(module: SourceModule, manifest: GuoAppManifest,
                network: WhitelistNetworkClient, storageRoot: URL) {
        self.module = module
        self.manifest = manifest
        self.network = network
        self.whitelist = HostsWhitelist(hosts: module.hosts)
        self.bridge = DefaultHostBridge(
            sourceID: module.id, hosts: module.hosts,
            network: network, storageRoot: storageRoot
        )
    }

    public func categories() async throws -> [MediaCategory] {
        guard let urlText = manifest.entry?["categories"],
              let url = URL(string: urlText) else {
            return [MediaCategory(id: "all", name: "全部")]
        }
        let object = try await fetchObject(url)
        guard let list = object["list"] as? [[String: Any]] else {
            return [MediaCategory(id: "all", name: "全部")]
        }
        return list.compactMap { item in
            guard let id = mapField(item, key: "id", fallback: "type_id"),
                  let name = mapField(item, key: "name", fallback: "type_name") else { return nil }
            return MediaCategory(id: id, name: name)
        }
    }

    public func catalogPage(category: String, page: Int) async throws -> (list: [MediaItem], hasMore: Bool) {
        guard let template = manifest.entry?["catalog"] else {
            throw SandboxError.notImplemented("catalog entry")
        }
        let urlString = template
            .replacingOccurrences(of: "{class}", with: category)
            .replacingOccurrences(of: "{page}", with: String(page))
        guard let url = URL(string: urlString) else {
            throw WhitelistError.blockedHost(template)
        }
        let object = try await fetchObject(url)
        guard let list = object["list"] as? [[String: Any]] else { return ([], false) }
        let items = list.compactMap { item -> MediaItem? in
            guard let title = mapField(item, key: "title", fallback: "vod_name") else { return nil }
            let originID = mapField(item, key: "id", fallback: "vod_id") ?? title
            let cover = mapField(item, key: "cover", fallback: "vod_pic").flatMap(URL.init(string:))
            return MediaItem(
                sourceId: module.id, originId: originID, title: title, cover: cover,
                remark: mapField(item, key: "remark", fallback: "vod_remark")
            )
        }
        let total = (object["total"] as? NSNumber)?.intValue ?? items.count
        let pageCount = (object["pagecount"] as? NSNumber)?.intValue ?? page
        return (items, page < max(total, pageCount))
    }

    public func detail(id: String) async throws -> MediaDetail {
        guard let template = manifest.entry?["detail"] else {
            throw SandboxError.notImplemented("detail entry")
        }
        let urlString = template.replacingOccurrences(of: "{id}", with: id)
        guard let url = URL(string: urlString) else {
            throw WhitelistError.blockedHost(template)
        }
        let object = try await fetchObject(url)
        guard let item = (object["list"] as? [[String: Any]])?.first else {
            throw JSONC.ParseError.invalidJSON("详情为空")
        }
        let title = mapField(item, key: "title", fallback: "vod_name") ?? ""
        let playFrom = mapField(item, key: "playFrom", fallback: "vod_play_from") ?? ""
        let playURL = mapField(item, key: "playURL", fallback: "vod_play_url") ?? ""
        let lines = VodTextParser.parseLines(playFrom: playFrom, playURL: playURL,
                                             sourceId: module.id, originId: id)
        let episodeMap = VodTextParser.episodes(from: lines, sourceId: module.id, originId: id)
        let cover = mapField(item, key: "cover", fallback: "vod_pic").flatMap(URL.init(string:))
        let mediaItem = MediaItem(sourceId: module.id, originId: id, title: title, cover: cover)
        return MediaDetail(
            item: mediaItem,
            description: mapField(item, key: "desc", fallback: "vod_content"),
            actors: (mapField(item, key: "actors", fallback: "vod_actor") ?? "")
                .split(separator: ",").map(String.init),
            directors: (mapField(item, key: "directors", fallback: "vod_director") ?? "")
                .split(separator: ",").map(String.init),
            lines: episodeMap
        )
    }

    public func resolveMedia(episodeID: String) async throws -> MediaSource {
        guard let template = manifest.entry?["play"] else {
            throw SandboxError.notImplemented("play entry")
        }
        let urlString = template.replacingOccurrences(of: "{id}", with: episodeID)
        guard let url = URL(string: urlString) else {
            throw WhitelistError.blockedHost(template)
        }
        let object = try await fetchObject(url)
        let rawURL = (object["url"] as? String) ?? ""
        let resolved = VodTextParser.resolvePlayURL(rawURL, parses: [])
        guard let playURL = resolved.url else {
            throw JSONC.ParseError.invalidJSON("播放地址为空")
        }
        let headers = (object["header"] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
        return MediaSource(
            url: playURL,
            headers: headers,
            format: .infer(urlString: playURL.absoluteString),
            needsParse: resolved.needsParse,
            parserName: resolved.parser
        )
    }

    // MARK: - helpers

    func fetchObject(_ url: URL) async throws -> [String: Any] {
        if let cached = bridge.cacheGet(key: url.absoluteString) {
            return try JSONC.parseObject(String(data: cached, encoding: .utf8) ?? "")
        }
        let data = try await bridge.fetch(
            url: url, method: "GET",
            headers: manifest.headers ?? [:],
            body: nil
        )
        bridge.cacheSet(key: url.absoluteString, value: data, ttl: 300)
        return try JSONC.parseObject(String(data: data, encoding: .utf8) ?? "")
    }

    /// mapping.fields 支持："title" → "vod_name"（fallback 为 CatVod 传统字段名）
    func mapField(_ object: [String: Any], key: String, fallback: String) -> String? {
        let mappedKey = manifest.mapping?.fields?[key] ?? fallback
        if let value = object[key] as? String { return value }
        if let value = object[mappedKey] as? String { return value }
        if let value = object[mappedKey] as? NSNumber { return value.stringValue }
        if let value = object[key] as? NSNumber { return value.stringValue }
        return nil
    }
}
