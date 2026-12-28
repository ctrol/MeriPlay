import Foundation
import MobileVLCKit
import UIKit
import MeriCore

/// MobileVLCKit 兼容引擎（§3.1 / M2-2）：
/// - 覆盖 MKV/AVI/TS/FLV/RTMP/RTSP 等系统引擎不支持的容器与协议
/// - 硬解失败自动回退软解（VLC 内置）；网络缓存 1.5 s
/// - LGPL-2.1 合规：经 CocoaPods `use_frameworks!` 以**动态框架**链接（见 Podfile）
/// - 线程约束：全部可变状态仅主线程访问（VLC delegate 回调统一切回主线程），
///   与 SystemPlayerEngine 一致声明 @unchecked Sendable 以兼容 Swift 6 并发检查。
final class VLCPlayerEngine: NSObject, MeriPlayerEngine, VLCMediaPlayerDelegate, @unchecked Sendable {

    let kind: PlayerEngineKind = .vlckit

    var onState: ((EnginePlaybackState) -> Void)?
    var onTimeTick: ((_ position: Double, _ duration: Double) -> Void)?
    var supportsPictureInPicture: Bool { false }   // VLCKit 不支持 PiP（P-05 仅系统引擎）

    private let player: VLCMediaPlayer
    private var pendingURL: URL?
    private var pendingRate: Float = 1.0
    private var pendingResume: Double?
    private var pendingAutoplay = true
    private var didResume = false
    private var tornDown = false

    init(options: [String] = ["--network-caching=1500", "--avcodec-hw=any"]) {
        player = VLCMediaPlayer(options: options)
        super.init()
        player.delegate = self
    }

    func attach(canvas: UIView) {
        player.drawable = canvas
        // prepare 先于 attach 的场景：此刻应用 pending 媒体
        if let url = pendingURL {
            let pending = (url: url, rate: pendingRate, autoplay: pendingAutoplay, resume: pendingResume)
            pendingURL = nil
            applyMedia(url: pending.url, rate: pending.rate, autoplay: pending.autoplay, resumeAt: pending.resume)
        }
    }

    func prepare(url: URL, rate: Float, autoplay: Bool, resumeAt: Double?) {
        tornDown = false
        didResume = false
        pendingResume = resumeAt
        pendingRate = rate
        pendingAutoplay = autoplay
        // drawable 未就绪：缓存，attach 后应用
        guard player.drawable != nil else {
            pendingURL = url
            onState?(.preparing)
            return
        }
        applyMedia(url: url, rate: rate, autoplay: autoplay, resumeAt: resumeAt)
    }

    private func applyMedia(url: URL, rate: Float, autoplay: Bool, resumeAt: Double?) {
        let media = VLCMedia(url: url)
        media.addOption(":network-caching=1500")
        player.media = media
        player.rate = autoplay ? rate : 0
        if autoplay {
            player.play()
        }
        onState?(.buffering)
    }

    func play() { player.play() }
    func pause() { player.pause() }

    func stop() {
        player.stop()
        onState?(.stopped)
    }

    func setRate(_ rate: Float) {
        player.rate = rate
    }

    func seek(to seconds: Double) {
        let ms = Int(max(0, seconds) * 1000)
        // VLCTime 的 Swift 导入初始化器为 init(int:)
        player.time = VLCTime(int: Int32(clamping: ms))
    }

    func teardown() {
        guard !tornDown else { return }
        tornDown = true
        player.stop()
        player.drawable = nil
        player.delegate = nil
        onState = nil
        onTimeTick = nil
    }

    // MARK: - VLCMediaPlayerDelegate

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.tornDown else { return }
            switch self.player.state {
            case .buffering, .opening:
                self.onState?(.buffering)
            case .playing:
                self.applyPendingResume()
                self.onState?(.playing)
            case .paused:
                self.onState?(.paused)
            case .stopped:
                self.onState?(.stopped)
            case .error:
                self.onState?(.failed(reason: "MobileVLCKit 解码失败（已尝试硬解/软解）"))
            default:
                break
            }
        }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.tornDown else { return }
            let position = Double(self.player.time.intValue) / 1000.0
            let duration = Double(self.player.media?.length.intValue ?? 0) / 1000.0
            self.onTimeTick?(position, duration.isFinite && duration > 0 ? duration : 0)
        }
    }

    /// resumeAt：首次进入 playing 后定位（VLC 需缓冲就绪才可 seek）
    private func applyPendingResume() {
        guard !didResume, let resume = pendingResume, resume > 0 else { return }
        didResume = true
        seek(to: resume)
    }
}
