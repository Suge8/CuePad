import CueStore
import SwiftUI

/// 手机总览里等你的一张（`WaitCards`）：上面一行是哪件、哪家 Agent、等了多久，底下是要你定的那一句，再底下是状态色的浪（`StateGrain`）。
/// 小的那几张上面只写项目：那一句已经认得出是哪件。
struct BoardWaitTile: View {
    enum Room {
        /// 等你的只有它、最急的、其余的
        case whole, lead, small

        /// 字底下给浪留的空，与浪自己多高：浪尖漫到末行字的两旁
        var shore: CGFloat {
            switch self {
            case .whole: 176
            case .lead: 80
            case .small: 40
            }
        }

        var depth: CGFloat {
            switch self {
            case .whole: 260
            case .lead: 170
            case .small: 84
            }
        }
    }

    let ask: TaskBoard.Held.Ask
    let since: Date
    let project: Project?
    let room: Room
    let ebbs: Bool
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let shown = workspace.shown(ask.agent), small = room == .small, radius = small ? Radius.sheet : Radius.field
        VStack(alignment: .leading, spacing: small ? Spacing.tight : Spacing.item) {
            (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Spacing.item))) {
                heading.frame(maxWidth: .infinity, alignment: .leading)
                HStack(alignment: .firstTextBaseline, spacing: Spacing.glyph) {
                    AgentMark(session: ask.session, font: font, named: false)
                    if workspace.answered(ask) { Text("回答已写好") } else { TimeSpent(clock: .waiting(since: since)) }
                }
                .fixedSize()
            }
            .font(font).foregroundStyle(palette.ink3).lineLimit(1)
            // 要你定什么多半在句尾：放不下时截末行的开头
            Text(unwidowed: ask.line(shown)).font(small ? Typography.body : Typography.lead).lineLimit(small ? 2 : 4).truncationMode(.head)
                .lineSpacing(small ? 0 : Typography.lineSpacing).foregroundStyle(palette.ink).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(small ? Spacing.group : Spacing.panel).padding(.bottom, room.shore)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .waves(shown, of: ask.session.id, radius: radius, depth: room.depth, ebbs: ebbs)
        .paper(cornerRadius: radius)
        .contentShape(.rect(cornerRadius: radius))
    }

    @ViewBuilder private var heading: some View {
        let name = Text(verbatim: ask.agent.name(at: workspace.services.speech).title.textGlyphs)
        if room == .small {
            if let project { Text(verbatim: project.shownName) } else { name }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                name.foregroundStyle(palette.ink2)
                if let project { BoardProjectTag(project: project, font: font).fixedSize() }
            }
        }
    }

    private var font: Font { room == .small ? Typography.meta : Typography.secondary }
}
