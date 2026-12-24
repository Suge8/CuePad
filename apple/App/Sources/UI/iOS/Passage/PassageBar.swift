#if os(iOS)
import SwiftUI

/// 选中一段后浮在它旁边的一条。不用系统的 `UIEditMenuInteraction`：它横排的那条只画字，`UIAction` 给了图、`preferredElementSize` 换哪一档都不画图标。
struct PassageBar: View {
    let copy: () -> Void
    let annotate: (() -> Void)?
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 0) {
            item("复制", icon: .copy, action: copy)
            if let annotate {
                Rectangle().fill(palette.hair).frame(width: 1, height: Spacing.block)
                item("批注", icon: .annotate, action: annotate)
            }
        }
        .foregroundStyle(palette.ink)
        .glass(in: .capsule, interactive: true)
        .fixedSize()
    }

    private func item(_ title: LocalizedStringResource, icon: Icon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, icon: icon)
                .font(Typography.secondary).lineLimit(1).fixedSize()
                .padding(.horizontal, Spacing.block).frame(height: ControlSize.target)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
    }
}
#endif
