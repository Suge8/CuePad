import CueStore
import SwiftUI

/// 卡底行尾就地处理的那颗，没有要处理的不占地方
struct BoardRescue: View {
    let session: SessionState
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        let rescue = SessionRescue.of(session)
        TurnCell(shows: rescue, alignment: .trailing) { button(rescue).padding(.leading, Spacing.item) }
    }

    private func button(_ rescue: SessionRescue?) -> some View {
        Group {
            switch rescue {
            case .usage(let url): Link(destination: url) { face { Text("管理额度").font(Typography.label).padding(.horizontal, Spacing.group) } }
            case .retry: Button { workspace.retry(session) } label: { face { RescueDisc.glyph(.retry, "重试") } }
            case .compact: Button { workspace.compact(SessionAddress(session)) } label: { face { RescueDisc.glyph(.compacting, "立即压缩") } }
            case nil: EmptyView()
            }
        }
        .buttonStyle(PressStyle(.button))
        .padding(-RescueDisc.reach)
        .fixedSize()
    }

    private func face(@ViewBuilder _ label: () -> some View) -> some View {
        label().rescueFace(palette)
            .padding(RescueDisc.reach).contentShape(.rect)
    }
}

struct RescueDisc: View {
    let icon: Icon
    let title: LocalizedStringResource
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) { Self.glyph(icon, title).rescueFace(palette).padding(Self.reach).contentShape(.rect) }
            .buttonStyle(PressStyle(.button))
            .padding(-Self.reach)
    }

    static func glyph(_ icon: Icon, _ title: LocalizedStringResource) -> some View {
        Label { Text(title) } icon: { SpinGlyph(icon: icon) }.labelStyle(.iconOnly).font(font).frame(width: TaskNextMark.disc).help(Text(title))
    }

    fileprivate static let reach = (TaskNextMark.target - TaskNextMark.disc) / 2
    #if os(macOS)
    private static let font = Glyph.small
    #else
    private static let font = Typography.captionBold
    #endif
}

private extension View {
    func rescueFace(_ palette: Palette) -> some View {
        foregroundStyle(palette.ink).frame(height: TaskNextMark.disc).background(palette.fill, in: .capsule).pressFace(.capsule)
    }
}
