import CueStore
import SwiftUI

/// 答完这一件之后的下一件：等你的那一列（`SessionRailData.waiting`，会话条、看板同一份）里除了这一条最先等你的。
enum NextWait {
    static func waits(_ session: SessionState, in workspace: Workspace) -> Bool {
        workspace.services.sessionFeed.rail.waiting.contains { $0.agent.state.sessionID == session.sessionID }
    }

    /// 这一条还在等他（答案还没落库，或又问了一条）时没有。
    static func after(_ session: SessionState, in workspace: Workspace) -> SessionRailRows.Item? {
        guard session.state != .known(.waitingForUser), !waits(session, in: workspace) else { return nil }
        return SessionRailRows(workspace.services.sessionFeed.rail, pulse: workspace.pulse, at: workspace.services.speech).waiting.first
    }
}

struct NextWaitCard: View {
    let item: SessionRailRows.Item
    let open: () -> Void
    @Environment(\.palette) private var palette

    private static let shore: CGFloat = 12
    private static let waves: CGFloat = 44

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: Spacing.hair) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    Text(verbatim: item.name.title).font(Typography.bodyStrong).foregroundStyle(palette.ink).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: Spacing.tight) {
                        Text("下一件等你的")
                        Image(.forward).readerHidden(true)
                    }
                    .font(Typography.meta).foregroundStyle(palette.ink3).fixedSize()
                }
                if let ask = item.ask { Text(verbatim: ask).font(Typography.secondary).foregroundStyle(palette.ink2).lineLimit(1).truncationMode(.middle) }
            }
            .padding(.horizontal, Spacing.block).padding(.vertical, Spacing.group).padding(.bottom, Self.shore)
            .frame(maxWidth: .infinity, alignment: .leading)
            .waves(item.shown, of: item.session.id, radius: Radius.field, depth: Self.waves)
            .dockedPaper()
            .pressFace(.rect(cornerRadius: Radius.field))
        }
        .buttonStyle(PressStyle(.button))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("下一件等你的：\(Dotted(item.name.title, item.name.step, item.ask).spoken)"))
        .accessibilityAddTraits(.isButton)
    }
}
