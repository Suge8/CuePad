import CueStore
import SwiftUI

/// 项目页的一格：名字写在它的颜色上，底下一句此刻怎样，最要紧的那样先说
struct ProjectCard: View {
    let project: Project
    let waiting, running, openTasks: Int
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.hair) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.glyph) {
                Text(verbatim: project.shownName).font(Typography.heading).foregroundStyle(palette.ink).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if project.isPinned {
                    Image(.pin).font(Glyph.small).foregroundStyle(palette.ink2).iconLabel("已置顶")
                }
            }
            state.font(Typography.secondary).foregroundStyle(palette.ink2).lineLimit(1)
        }
        .padding(Spacing.block)
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: .infinity, alignment: .topLeading)
        .background { ProjectCoverImage(project) }
        .clipShape(.rect(cornerRadius: Radius.sheet))
        .contentShape(.rect(cornerRadius: Radius.sheet))
        .accessibilityElement(children: .combine)
    }

    private static let height: CGFloat = 124

    @ViewBuilder private var state: some View {
        if waiting > 0 { Text("\(waiting) 件等你") } else if running > 0 { Text("\(running) 件进行中") } else if openTasks > 0 { Text("\(openTasks) 未完成") }
    }
}
