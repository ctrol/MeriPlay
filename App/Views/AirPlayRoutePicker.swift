import SwiftUI
import AVKit

/// 系统 AirPlay 路由选择器（P2，iOS 原生能力；无需额外权限）
struct AirPlayRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.activeTintColor = Theme.accent
        view.tintColor = .secondary
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
