import Foundation

/// 引擎调度（P-11 / §3.1 自动规则）：
/// 自动档按格式/协议判定；失败降级；手动档强制指定。
public enum EnginePreference: String, Codable, CaseIterable, Sendable {
    case auto, system, compatible

    public var label: String {
        switch self {
        case .auto: return "自动"
        case .system: return "系统（AVPlayer）"
        case .compatible: return "兼容（MobileVLCKit）"
        }
    }
}

public enum PlayerEngineKind: String, CaseIterable, Sendable {
    case avplayer, vlckit

    public var label: String {
        switch self {
        case .avplayer: return "AVPlayer"
        case .vlckit: return "MobileVLCKit"
        }
    }
}

public enum EngineScheduler {
    /// 「自动」档判定规则（§3.1）：
    /// 1) HLS/MP4/MOV 或本地 127.0.0.1 流（MP4）→ AVPlayer
    /// 2) MKV/AVI/TS/FLV/RTMP/RTSP → MobileVLCKit
    /// 3) other → 先 AVPlayer，起播失败自动降级
    public static func resolve(for source: MediaSource, preference: EnginePreference) -> PlayerEngineKind {
        switch preference {
        case .system: return .avplayer
        case .compatible: return .vlckit
        case .auto:
            switch source.format {
            case .hls, .mp4, .mov:
                return .avplayer
            case .mkv, .avi, .ts, .flv, .rtmp, .rtsp:
                return .vlckit
            case .other:
                // 本地流服务输出 mp4 的情况已被 format 覆盖；其余先系统引擎
                return .avplayer
            }
        }
    }

    /// 失败降级：AVPlayer 失败（非网络错误）→ 切兼容引擎；反之亦然。
    public static func fallback(for current: PlayerEngineKind) -> PlayerEngineKind? {
        switch current {
        case .avplayer: return .vlckit
        case .vlckit: return .avplayer
        }
    }
}
