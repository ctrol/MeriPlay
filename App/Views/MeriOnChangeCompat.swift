import SwiftUI

/// iOS 15.5+ 通用的 `onChange`（忽略新旧值，仅响应变化）。
///
/// SwiftUI 在 iOS 17 弃用单参数 `onChange(of:perform:)`，而双参数变体需 iOS 17；
/// 本封装以 `#available` 分区调用对应签名，编译器在 `< iOS 17` 分支不会发出
/// 弃用诊断，因此可与 App 目标的 `SWIFT_TREAT_WARNINGS_AS_ERRORS = YES` 共存。
struct MeriOnChangeCompat<Value: Equatable, Content: View>: View {
    let value: Value
    let action: (Value) -> Void
    let content: Content

    var body: some View {
        if #available(iOS 17.0, *) {
            content.onChange(of: value) { _, new in action(new) }
        } else {
            content.onChange(of: value) { new in action(new) }
        }
    }
}

extension View {
    /// 与 SwiftUI `onChange(of:perform:)` 同签名与语义（首帧不触发），兼容 iOS 15.5+。
    func meriOnChange<Value: Equatable>(
        of value: Value,
        perform action: @escaping (Value) -> Void
    ) -> some View {
        MeriOnChangeCompat(value: value, action: action, content: self)
    }
}
