import Foundation

/// 统一来源模型 SourceModule（§2.2）：所有来源汇入 SourceStore，统一 ID `<sourceId>::<originId>`。
public struct SourceModule: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    public var origin: OriginType
    /// vod / live / bt
    public var kind: ModuleKind
    /// GuoApp api 版本（1/2），BT 模块与本地能力为 nil
    public var api: Int?
    /// 域名白名单（空列表对 guoapp/bt 属校验失败）
    public var hosts: [String]
    /// 限制级标记，默认禁用
    public var adult: Bool
    /// 启用状态（不可用站点强制 false 且禁止启用）
    public var enabled: Bool
    /// 可用性（预检失败 / 不兼容则 false）
    public var available: Bool
    /// 预检生成的兼容徽章（FongMi 订阅时为逐站点统计摘要）
    public var compatibilityBadge: String?
    /// 执行引擎：QuickJS 沙箱（含 main.js）/ 原生声明式 / 需云桥
    public var engine: ModuleEngine
    /// 解析器名（纯配置模块）：VodHttpParser / BtRuleParser 等
    public var parserName: String?
    /// 声明域名展示与权限审核用
    public var manifestSHA256: String?
    /// FongMi 订阅：原始 VodConfig 已缓存到 Documents 后的站点列表
    public var sites: [FongMiSite]?
    /// FongMi 订阅：解析规则 `parses`（M3-1 云解析链，P-09）
    public var parses: [FongMiParse]?
    /// FongMi 订阅：内嵌直播分组（M4-2，L-01）
    public var liveGroups: [LiveGroup]?
    /// FongMi 订阅：远端直播列表 URL 引用（M4-2，L-01）
    public var liveSources: [LiveSourceRef]?
    /// 模块更新地址（S-09，M5-1）
    public var updateURL: String?
    /// BT 模块搜索入口（v1）
    public var btSearch: BTSearchRule?

    public init(
        id: String, name: String, version: String, origin: OriginType, kind: ModuleKind,
        api: Int? = nil, hosts: [String] = [], adult: Bool = false, enabled: Bool = false,
        available: Bool = true, compatibilityBadge: String? = nil, engine: ModuleEngine,
        parserName: String? = nil, manifestSHA256: String? = nil,
        sites: [FongMiSite]? = nil, parses: [FongMiParse]? = nil,
        liveGroups: [LiveGroup]? = nil, liveSources: [LiveSourceRef]? = nil,
        updateURL: String? = nil, btSearch: BTSearchRule? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.origin = origin
        self.kind = kind
        self.api = api
        self.hosts = hosts
        self.adult = adult
        self.enabled = enabled
        self.available = available
        self.compatibilityBadge = compatibilityBadge
        self.engine = engine
        self.parserName = parserName
        self.manifestSHA256 = manifestSHA256
        self.sites = sites
        self.parses = parses
        self.liveGroups = liveGroups
        self.liveSources = liveSources
        self.updateURL = updateURL
        self.btSearch = btSearch
    }
}

/// FongMi `lives[].url[]` 远端直播订阅引用（M4-2）
public struct LiveSourceRef: Codable, Hashable, Sendable {
    public var name: String
    public var urls: [URL]
    public var epgURL: URL?

    public init(name: String, urls: [URL], epgURL: URL? = nil) {
        self.name = name
        self.urls = urls
        self.epgURL = epgURL
    }
}

public enum ModuleKind: String, Codable, Sendable {
    case vod, live, bt
}

public enum ModuleEngine: String, Codable, Sendable {
    /// zip 含 main.js：QuickJS-NG 沙箱解释执行
    case quickjsSandbox
    /// 纯配置模块：Swift 编译期解析器
    case nativeDeclared
    /// 依赖云桥（JAR 站点）
    case cloudBridge
    /// 本地能力（无清单）
    case builtin
}

/// FongMi VodConfig 中的站点（v1：保留静态可表达字段）
public struct FongMiSite: Codable, Hashable, Sendable {
    public var key: String
    public var name: String
    /// 0/1/3/4
    public var type: Int
    public var api: String
    public var ext: String?
    public var searchable: Int?
    public var filterable: Int?
    public var engine: SiteEngine
    public var enabled: Bool

    public init(key: String, name: String, type: Int, api: String, ext: String? = nil,
                searchable: Int? = nil, filterable: Int? = nil, engine: SiteEngine, enabled: Bool) {
        self.key = key
        self.name = name
        self.type = type
        self.api = api
        self.ext = ext
        self.searchable = searchable
        self.filterable = filterable
        self.engine = engine
        self.enabled = enabled
    }
}

/// BT 模块搜索规则（bt-manifest.json schema v1，T-05）
public struct BTSearchRule: Codable, Hashable, Sendable {
    public var url: String
    public var page: String?
    /// selectors 字段映射：row/title/size/seeds/magnet
    public var selectors: [String: String]

    public init(url: String, page: String? = nil, selectors: [String: String] = [:]) {
        self.url = url
        self.page = page
        self.selectors = selectors
    }
}

extension BTSearchRule {
    private enum CodingKeys: String, CodingKey { case url, page, selectors }

    /// manifest 的 search 可省略 selectors（安装时不强制，搜索时再校验 row）
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try container.decode(String.self, forKey: .url)
        page = try container.decodeIfPresent(String.self, forKey: .page)
        selectors = try container.decodeIfPresent([String: String].self, forKey: .selectors) ?? [:]
    }
}
