import SwiftUI

/// 一列只露前几件，其余收着、点开就地摊开：等你的小卡与进行中的行同一条规则。只多一件时不收，收成一条也占一行。
enum Overflow {
    private static let most = 4

    static func hides(_ count: Int) -> Bool { count > most + 1 }
    static func shown(_ count: Int, open: Bool) -> Int { open || !hides(count) ? count : most }
}

struct OverflowButton<Marks: View>: View {
    let hidden: Int
    @Binding var open: Bool
    @ViewBuilder let marks: Marks
    @Environment(\.palette) private var palette

    var body: some View {
        Button { withAnimation(Motion.nudge ?? Motion.fade) { open.toggle() } } label: {
            HStack(spacing: Spacing.item) {
                marks
                Text(open ? "收起" : "还有 \(hidden) 件").contentTransition(.opacity)
                OpenChevron(open: open)
            }
            .font(Typography.secondary).foregroundStyle(palette.ink2).lineLimit(1).fixedSize()
            .contentShape(.rect.inset(by: -Spacing.group))
        }
        .buttonStyle(PressStyle(.inline))
        .accessibilityValue(open ? Text("已展开") : Text("已折叠"))
    }
}

struct OpenChevron: View {
    let open: Bool
    @Environment(\.palette) private var palette

    var body: some View { Chevron(.expand).foregroundStyle(palette.ink3).rotationEffect(.degrees(open ? 180 : 0)) }
}
