import Foundation

/// 四类来源（S-04）：界面颜色与身份标识的唯一事实来源。
public enum OriginType: String, Codable, CaseIterable, Sendable {
    /// 蓝色：FongMi 订阅（VodConfig JSON / lives / M3U / TXT）
    case fongmi
    /// 紫色：GuoApp 站源模块（manifest.json + main.js，QuickJS 沙箱）
    case guoapp
    /// 青色：BT 模块（MeriPlay 自有 bt-manifest.json，非 GuoApp 生态）
    case bt
    /// 灰色：本地能力（本机 .torrent / magnet:，常驻不可卸载）
    case local

    public var label: String {
        switch self {
        case .fongmi: return "FongMi 订阅"
        case .guoapp: return "GuoApp 模块"
        case .bt: return "BT 模块"
        case .local: return "本地能力"
        }
    }

    /// 原型与 App 共用的十六进制颜色值（品牌视觉规范 §4.3）
    public var hexColor: String {
        switch self {
        case .fongmi: return "#3D7BFF"
        case .guoapp: return "#8E6BF0"
        case .bt: return "#2FB6A9"
        case .local: return "#8A918E"
        }
    }

    public var formatLabel: String {
        switch self {
        case .fongmi: return "VodConfig JSON / M3U"
        case .guoapp: return "manifest.json · schema v1"
        case .bt: return "bt-manifest.json · schema v1"
        case .local: return "magnet: / .torrent"
        }
    }
}

/// 模块内的源站点执行引擎判定（S-03 预检分流）
public enum SiteEngine: String, Codable, Sendable {
    /// type 0/1/4：HTTP/XML/JSON 静态源，直接可用
    case vodHTTP = "vod_http"
    /// type 3 且 api 指向 .js / js_ 前缀：QuickJS 沙箱可跑
    case jsSpider = "js_spider"
    /// type 3 且 api 为 csp_*（JAR，多为 Android dex）：设备端不可运行
    case needCloudBridge = "need_cloud_bridge"
    /// 其他未知形态
    case incompatible
}

extension SiteEngine {
    public var badge: String {
        switch self {
        case .vodHTTP: return "Vod-HTTP"
        case .jsSpider: return "JS-Spider"
        case .needCloudBridge: return "需云桥"
        case .incompatible: return "不兼容"
        }
    }
}
