import SwiftUI
import AVKit
import UIKit
import MeriCore

/// 播放器（P-01/P-05/P-06/P-11）：双引擎统一调度。
/// - 自动档按 EngineScheduler 判定（HLS/MP4 → AVPlayer；MKV/AVI/RTMP → VLCKit）
/// - 失败自动降级一次（AVPlayer ↔ VLCKit），进度继承
/// - 倍速记忆（P-03）；系统引擎支持 PiP（P-05）
struct PlayerScreen: View {
    @EnvironmentObject var model: AppModel
    @State private var engine: MeriPlayerEngine?
    @State private var engineKind: PlayerEngineKind = .avplayer
    @State private var rate: Float = 1.0
    @State private var position: Double = 0
    @State private var duration: Double = 0
    @State private var state: EnginePlaybackState = .preparing
    @State private var didFallback = false
    @State private var isPlaying = false
    @State private var lastProgressSave = Date.distantPast
    @State private var showDLNA = false
    let source: MediaSource
    /// 观看历史键（M4-1：播放进度自动持久化，断点续播）
    var historyID: String? = nil
    var historyTitle: String? = nil
    var resumeAt: Double? = nil
    var siteKey: String? = nil
    /// 直播频道不写入观看历史与断点（M4-2）
    var isLive: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            surface
                .frame(maxHeight: 300)
                .background(Color.black)

            controls
        }
        .navigationTitle(source.title.isEmpty ? "播放" : source.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showDLNA) {
            DLNAPickerSheet(source: source)
                .environmentObject(model)
        }
        .onAppear(perform: startEngine)
        .onDisappear {
            saveProgress()
            engine?.teardown()
            engine = nil
        }
    }

    /// 统一渲染画布：引擎通过 attach(canvas:) 挂自己的 layer/drawable
    var surface: some View {
        PlayerSurface(engine: engine)
    }

    @ViewBuilder
    private var controls: some View {
        List {
            Section("状态") {
                LabeledRow(label: "URL", value: source.url.absoluteString)
                LabeledRow(label: "格式", value: source.format.rawValue.uppercased())
                LabeledRow(label: "解码引擎", value: engineKind.label)
                LabeledRow(label: "播放状态", value: stateLabel)
                if duration > 0 {
                    LabeledRow(label: "进度", value: timeLabel(position) + " / " + timeLabel(duration))
                }
                if source.needsParse {
                    Label("需解析链路（\(source.parserName ?? "parses")）", systemImage: "arrow.triangle.branch")
                        .font(.system(size: 12))
                        .foregroundColor(.orange)
                }
                if case .failed(let reason) = state {
                    Label(reason, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundColor(.red)
                }
            }

            Section("控制") {
                HStack(spacing: 24) {
                    Button {
                        togglePlay()
                    } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 18))
                    }
                    .buttonStyle(.plain)

                    if duration > 0 {
                        Slider(
                            value: Binding(
                                get: { duration > 0 ? min(position / duration, 1) : 0 },
                                set: { fraction in
                                    let target = fraction * duration
                                    position = target
                                    engine?.seek(to: target)
                                }
                            ),
                            in: 0...1
                        )
                    }
                }
                .buttonStyle(.plain)

                if engine?.supportsPictureInPicture == true {
                    Button {
                        if let systemEngine = engine as? SystemPlayerEngine,
                           systemEngine.startPictureInPicture() {
                            model.showToast("已进入画中画（P-05）")
                        } else {
                            model.showToast("画中画暂不可用（需全屏/后台条件）")
                        }
                    } label: {
                        Label("画中画（P-05，系统引擎）", systemImage: "pip.enter")
                            .foregroundColor(Theme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            Section("倍速（P-03，记忆）") {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { value in
                    Button {
                        applyRate(Float(value))
                    } label: {
                        HStack {
                            Text("\(String(format: "%.2f", value))×")
                            Spacer()
                            if abs(rate - Float(value)) < 0.01 {
                                Image(systemName: "checkmark").foregroundColor(Theme.accent)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            Section("投播（P2）") {
                HStack(spacing: 10) {
                    AirPlayRoutePicker()
                        .frame(width: 34, height: 34)
                    Text("AirPlay（系统路由）").font(.system(size: 13))
                    Spacer()
                    Button {
                        showDLNA = true
                    } label: {
                        Label("DLNA 设备", systemImage: "tv.and.mediabox")
                            .font(.system(size: 13))
                            .foregroundColor(Theme.accent)
                    }
                    .buttonStyle(.plain)
                }
                Text("投播将当前媒体地址发送给用户在局域网内选择的设备；DLNA 仅扫描私网渲染设备。")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            Section {
                Button {
                    switchEngine(to: EngineScheduler.fallback(for: engineKind) ?? engineKind, resume: true)
                } label: {
                    Label("切换解码引擎（P-11 自动降级）", systemImage: "arrow.triangle.2.circlepath")
                        .foregroundColor(Theme.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.insetGrouped)
    }

    var stateLabel: String {
        switch state {
        case .preparing: return "准备中"
        case .buffering: return "缓冲中"
        case .playing: return "播放中"
        case .paused: return "已暂停"
        case .stopped: return "已停止"
        case .failed: return "失败"
        }
    }

    func timeLabel(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    // MARK: - 引擎生命周期

    func startEngine() {
        rate = model.settings.defaultRate
        engineKind = EngineScheduler.resolve(for: source, preference: model.settings.enginePreference)
        recordHistoryIfNeeded()
        createEngine(kind: engineKind)
    }

    /// 起播时写入/刷新历史元数据，后续由 onTimeTick 节流更新进度（M4-1 / P-06）
    func recordHistoryIfNeeded() {
        guard !model.settings.incognito, !isLive else { return }
        let key = historyID ?? WatchHistoryEntry.makeID(
            sourceId: "local", originId: source.url.absoluteString)
        let existing = model.playbackStore.entry(id: key)
        let entry = WatchHistoryEntry(
            id: key,
            sourceId: existing?.sourceId ?? "local",
            originId: existing?.originId ?? source.url.absoluteString,
            title: historyTitle ?? existing?.title ?? (source.title.isEmpty ? "本地播放" : source.title),
            coverURL: existing?.coverURL,
            episodeID: existing?.episodeID,
            episodeName: existing?.episodeName,
            lineName: existing?.lineName,
            position: existing?.position ?? 0,
            duration: existing?.duration ?? 0,
            updatedAt: Date(),
            playbackURL: source.url,
            playbackHeaders: source.headers,
            siteKey: siteKey ?? existing?.siteKey
        )
        model.playbackStore.record(entry)
        model.notifyHistoryChanged()
    }

    /// 恢复进度：仅恢复 5s 之后、距结尾 15s 之前的断点，避免从头/直接从结尾起播
    func initialResumePosition() -> Double? {
        if let resumeAt, resumeAt > 5 { return resumeAt }
        guard let key = historyID, let saved = model.playbackStore.entry(id: key),
              saved.position > 5 else { return nil }
        if saved.duration > 0 && saved.position > saved.duration - 15 { return nil }
        return saved.position
    }

    func createEngine(kind: PlayerEngineKind) {
        let newEngine = PlayerEngineFactory.make(kind: kind)
        newEngine.onState = { newState in
            self.handleState(newState)
        }
        newEngine.onTimeTick = { pos, dur in
            position = pos
            if dur > 0 { duration = dur }
            if Date().timeIntervalSince(lastProgressSave) >= 5 {
                saveProgress()
            }
        }
        engine = newEngine
        newEngine.prepare(url: source.url, rate: rate, autoplay: true,
                          resumeAt: initialResumePosition())
    }

    func saveProgress() {
        guard !model.settings.incognito, !isLive, position > 0 else { return }
        let key = historyID ?? "local::\(source.url.absoluteString)"
        lastProgressSave = Date()
        model.playbackStore.updateProgress(id: key, position: position, duration: duration)
        model.notifyHistoryChanged()
    }

    /// 切换/降级引擎：继承当前进度（resume: true 时 seek 到已播位置）
    func switchEngine(to kind: PlayerEngineKind, resume: Bool) {
        let resumeAt = resume ? position : nil
        engine?.teardown()
        engineKind = kind
        let newEngine = PlayerEngineFactory.make(kind: kind)
        newEngine.onState = { handleState($0) }
        newEngine.onTimeTick = { pos, dur in
            position = pos
            if dur > 0 { duration = dur }
        }
        engine = newEngine
        newEngine.prepare(url: source.url, rate: rate, autoplay: true, resumeAt: resumeAt)
        model.showToast("已切换引擎：\(kind.label)\(resumeAt != nil ? "（进度继承）" : "")")
    }

    func handleState(_ newState: EnginePlaybackState) {
        state = newState
        switch newState {
        case .playing: isPlaying = true
        case .paused, .stopped:
            isPlaying = false
            saveProgress()
        case .failed:
            isPlaying = false
            saveProgress()
            // P-11 自动降级：仅一次，避免 AVPlayer↔VLC 无限互切
            if !didFallback, let fallback = EngineScheduler.fallback(for: engineKind) {
                didFallback = true
                model.showToast("\(engineKind.label) 播放失败，自动降级到 \(fallback.label)")
                switchEngine(to: fallback, resume: true)
            }
        default: break
        }
    }

    func togglePlay() {
        if isPlaying {
            engine?.pause()
        } else {
            engine?.play()
        }
    }

    func applyRate(_ value: Float) {
        rate = value
        engine?.setRate(value)
        // settings.didSet 自动持久化（P-03 倍速记忆）
        model.settings.defaultRate = value
    }
}

/// 引擎画布桥接：SwiftUI → UIView 容器 → engine.attach(canvas:)
/// 关键点：UIViewRepresentable 的 makeUIView 只执行一次，
/// 切换引擎（@State engine 变更）必须经 updateUIView 重新 attach。
struct PlayerSurface: UIViewRepresentable {
    let engine: MeriPlayerEngine?

    final class Coordinator {
        var attachedEngine: MeriPlayerEngine?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        guard let engine, context.coordinator.attachedEngine !== engine else { return }
        context.coordinator.attachedEngine = engine
        // weak 引擎：若引擎已被 teardown 释放则跳过 attach
        DispatchQueue.main.async { [weak uiView, weak engine] in
            guard let uiView, let engine else { return }
            engine.attach(canvas: uiView)
        }
    }
}

/// 由观看历史条目还原起播源（用于「继续观看」一键断点续播，M4-1）
func mediaSource(from entry: WatchHistoryEntry) -> MediaSource? {
    guard let url = entry.playbackURL else { return nil }
    let title = entry.episodeName.map { "\(entry.title) · \($0)" } ?? entry.title
    return MediaSource(
        url: url,
        headers: entry.playbackHeaders,
        format: .infer(urlString: url.absoluteString),
        title: title
    )
}

/// 本地能力演示：从「粘贴 URL」直接播放（对应原型「本地能力」灰卡）。
struct LocalPlayView: View {
    @EnvironmentObject var model: AppModel
    @State private var urlText = ""
    @State private var source: MediaSource?
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("粘贴直连播放地址（本地能力 · 灰色）")
                .font(.system(size: 14, weight: .semibold))
            TextField("https://…/video.mp4", text: $urlText)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button {
                play()
            } label: {
                Text("播放")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Theme.accent)
                    .foregroundColor(.white)
                    .cornerRadius(12)
            }
            .buttonStyle(.plain)
            if let errorText {
                Text(errorText).font(.system(size: 12)).foregroundColor(.red)
            }
            if let source {
                PlayerScreen(source: source)
                    .environmentObject(model)
            }
            Spacer()
        }
        .padding(16)
        .navigationTitle("本地播放")
        .navigationBarTitleDisplayMode(.inline)
    }

    func play() {
        errorText = nil
        guard let url = URL(string: urlText.trimmingCharacters(in: .whitespaces)) else {
            errorText = "URL 格式不合法"
            return
        }
        source = MediaSource(
            url: url,
            format: .infer(urlString: url.absoluteString),
            title: "本地播放"
        )
    }
}
