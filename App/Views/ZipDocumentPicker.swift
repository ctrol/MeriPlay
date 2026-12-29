import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// GuoApp zip 文档选择器（UIKit 封装）。
///
/// 不直接用 SwiftUI `.fileImporter` 的原因（iOS 经典坑）：
/// 1. `.fileImporter` 嵌在 Sheet + NavigationView 内时，真机点选后 completion 可能不回调；
/// 2. 其返回的 URL 是 security-scoped，未及时 `startAccessingSecurityScopedResource()` 会读取失败；
/// 3. `.data`（public.data）是抽象父 UTI，与 `.zip` 同时声明会干扰文件选中态。
///
/// 这里以 `asCopy: true` 请求系统复制一份沙盒内可读副本，仅声明具体类型 `.zip`，
/// 并由最外层视图呈现，避免嵌套 Sheet 冲突。
struct ZipDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.zip],
            asCopy: true
        )
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPick: (URL) -> Void
        private let onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            // asCopy: true 通常已是可直接读取的副本；兼容个别系统仍返回安全作用域 URL
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            onPick(url)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
