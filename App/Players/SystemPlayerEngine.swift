import Foundation
import AVKit
import UIKit
import MeriCore

/// AVPlayer 主引擎（§3.1）：
/// - HLS/MP4/MOV 原生最优，支持 PiP（P-05）与后台音频
/// - `timeControlStatus` + `AVPlayerItem.status` 双观察映射统一状态
/// - 起播/解码失败 → `failed`，由 PlayerScreen 触发自动降级到 VLCKit
/// 线程约束：全部可变状态仅在 MainActor（SwiftUI 调用方 / KVO 回主线程 /
/// 周期时间观察者 queue: .main）访问；AVPlayer 与 AVPlayerLayer 自身即 @unchecked Sendable。
/// 声明 @unchecked Sendable 以满足 Task / DispatchQueue 的 @Sendable 闭包要求，
/// 并避免 warnings-as-errors 在 Swift 6 并发检查下升级为编译错误。
final class SystemPlayerEngine: NSObject, MeriPlayerEngine, @unchecked Sendable {

    let kind: PlayerEngineKind = .avplayer

    var onState: ((EnginePlaybackState) -> Void)?
    var onTimeTick: ((_ position: Double, _ duration: Double) -> Void)?
    var supportsPictureInPicture: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    let player = AVPlayer()
    private var playerLayer: AVPlayerLayer?
    private var pipController: AVPictureInPictureController?
    private var timeObserver: Any?
    private var playerObservers: [NSKeyValueObservation] = []
    private var itemObservers: [NSKeyValueObservation] = []
    private var pendingResume: Double?
    private var durationSeconds: Double = 0
    private var tornDown = false

    override init() {
        super.init()
        observePlayer()
    }

    func attach(canvas: UIView) {
        // 画布重建/重复 attach 时复用或迁移 layer，避免叠加多个渲染层
        if let existing = playerLayer {
            if existing.superlayer === canvas.layer {
                existing.frame = canvas.bounds
                return
            }
            existing.removeFromSuperlayer()
        }
        let layer = AVPlayerLayer()
        layer.player = player
        layer.videoGravity = .resizeAspect
        layer.frame = canvas.bounds
        canvas.layer.addSublayer(layer)
        playerLayer = layer
        // P-05：PiP 控制器在画布就绪后创建
        if AVPictureInPictureController.isPictureInPictureSupported() {
            pipController = AVPictureInPictureController(
                contentSource: .init(playerLayer: layer)
            )
        }
    }

    func prepare(url: URL, rate: Float, autoplay: Bool, resumeAt: Double?) {
        tornDown = false
        pendingResume = resumeAt
        durationSeconds = 0
        let item = AVPlayerItem(url: url)
        observeItem(item)
        player.replaceCurrentItem(with: item)
        player.rate = autoplay ? rate : 0
        onState?(.buffering)
        loadDuration(of: item)
    }

    func play() { player.play() }
    func pause() { player.pause() }
    func stop() { player.pause(); player.replaceCurrentItem(with: nil) }

    func setRate(_ rate: Float) {
        // 暂停态切倍速：保持暂停；播放态立即生效
        if player.timeControlStatus == .paused {
            player.rate = 0
        } else {
            player.rate = rate
        }
    }

    func seek(to seconds: Double) {
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func teardown() {
        guard !tornDown else { return }
        tornDown = true
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        playerObservers.forEach { $0.invalidate() }
        playerObservers = []
        itemObservers.forEach { $0.invalidate() }
        itemObservers = []
        player.pause()
        player.replaceCurrentItem(with: nil)
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
        pipController = nil
    }

    func startPictureInPicture() -> Bool {
        guard let pipController, pipController.isPictureInPicturePossible else { return false }
        pipController.startPictureInPicture()
        return true
    }

    // MARK: - 观察者

    private func observePlayer() {
        let statusObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            DispatchQueue.main.async {
                guard let self, !self.tornDown else { return }
                switch player.timeControlStatus {
                case .playing: self.onState?(.playing)
                case .paused: self.onState?(.paused)
                case .waitingToPlayAtSpecifiedRate: self.onState?(.buffering)
                @unknown default: break
                }
            }
        }
        playerObservers.append(statusObserver)

        // 0.5 s 时间心跳 → onTimeTick
        let interval = CMTime(value: 1, timescale: 2)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self, !self.tornDown else { return }
            let duration = self.durationSeconds
            self.onTimeTick?(time.seconds.isFinite && time.seconds > 0 ? time.seconds : 0, duration)
        }
    }

    private func observeItem(_ item: AVPlayerItem) {
        let status = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self, !self.tornDown else { return }
                switch item.status {
                case .failed:
                    let reason = item.error?.localizedDescription ?? "AVPlayer 无法播放该媒体"
                    self.onState?(.failed(reason: reason))
                case .readyToPlay:
                    self.applyPendingResume()
                    self.onState?(.buffering)
                default: break
                }
            }
        }
        itemObservers.append(status)

        // 网络缓冲断流提示（非致命，仅状态）
        let keepUp = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self, !self.tornDown, item.status == .readyToPlay else { return }
                self.onState?(item.isPlaybackLikelyToKeepUp ? .playing : .buffering)
            }
        }
        itemObservers.append(keepUp)
    }

    /// 引擎切换进度继承：item 就绪后一次性 seek 到续播位置（与 VLC 引擎行为对齐）
    private func applyPendingResume() {
        guard let resume = pendingResume, resume > 0 else { return }
        pendingResume = nil
        seek(to: resume)
    }

    /// 异步取时长（远程 HLS 资产不可同步读）
    private func loadDuration(of item: AVPlayerItem) {
        let asset = item.asset
        Task { [weak self] in
            let duration: Double
            if #available(iOS 16.0, *) {
                duration = (try? await asset.load(.duration).seconds) ?? 0
            } else {
                let time = asset.duration
                duration = time.seconds.isFinite && time.seconds > 0 ? time.seconds : 0
            }
            DispatchQueue.main.async {
                guard let self, !self.tornDown else { return }
                self.durationSeconds = duration
            }
        }
    }
}
