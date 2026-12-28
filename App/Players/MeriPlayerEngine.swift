import Foundation
import UIKit
import MeriCore

/// 播放引擎统一状态（P-06/P-11）：
/// `failed` 附带人类可读原因；调度层据此触发自动降级（EngineScheduler.fallback）。
public enum EnginePlaybackState: Equatable {
    case preparing
    case buffering
    case playing
    case paused
    case stopped
    case failed(reason: String)
}

/// 双引擎统一协议（§3.1）：
/// - `SystemPlayerEngine`：AVPlayer 主引擎（PiP / 省电 / HLS 原生）
/// - `VLCPlayerEngine`：MobileVLCKit 兼容引擎（MKV/AVI/TS/FLV/RTMP/RTSP）
///
/// 生命周期约定：`prepare` 可先于 `attach` 调用（引擎缓存 pending URL，
/// 画布到位后自动应用）；`teardown` 必须幂等且释放全部观察者。
protocol MeriPlayerEngine: AnyObject {
    var kind: PlayerEngineKind { get }

    /// 状态回调（引擎内部线程 → 由实现保证回调在主线程）
    var onState: ((EnginePlaybackState) -> Void)? { get set }
    /// 时间回调（position 秒 / duration 秒；duration <= 0 表示未知）
    var onTimeTick: ((_ position: Double, _ duration: Double) -> Void)? { get set }

    /// 是否支持画中画（P-05：仅 AVPlayer 引擎支持）
    var supportsPictureInPicture: Bool { get }

    /// 绑定渲染画布（容器 UIView；引擎负责挂自己的 layer/drawable）
    func attach(canvas: UIView)
    /// 装载媒体并准备播放
    func prepare(url: URL, rate: Float, autoplay: Bool, resumeAt: Double?)
    func play()
    func pause()
    func stop()
    func setRate(_ rate: Float)
    func seek(to seconds: Double)
    /// 释放资源（移除观察者、停引擎、解绑画布）
    func teardown()
}

/// 引擎工厂（§3.1 调度层调用点）
enum PlayerEngineFactory {
    static func make(kind: PlayerEngineKind) -> MeriPlayerEngine {
        switch kind {
        case .avplayer: return SystemPlayerEngine()
        case .vlckit: return VLCPlayerEngine()
        }
    }
}
