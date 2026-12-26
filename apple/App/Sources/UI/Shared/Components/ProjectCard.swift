import CueStore
import SwiftUI

struct ProjectCard: View {
    let project: Project
    let ideaCount: Int
    let openTasks: Int
    let modifiedAt: Date
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.aspectRatio(2.2, contentMode: .fit).overlay { ProjectCoverImage(project) }.clipped().layoutPriority(1)
            VStack(alignment: .leading, spacing: Spacing.tight) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.glyph) {
                    ProjectGlyph(project: project, size: Glyph.projectIdentity)
                    Text(verbatim: project.shownName)
                        .font(Typography.bodyStrong)
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if project.isPinned {
                        Image(.pin).font(Glyph.small).foregroundStyle(palette.ink2).iconLabel("已置顶")
                    }
                }
                metadata
            }
            .padding(.horizontal, Spacing.group)
            .padding(.vertical, Spacing.item)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(palette.note)
        .clipShape(.rect(cornerRadius: Radius.card))
        .paper(wash: palette.note)
        .contentShape(.rect(cornerRadius: Radius.card))
        .accessibilityElement(children: .combine)
    }

    private var metadata: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.item) { counts; updated }.fixedSize()
            HStack(spacing: Spacing.item) { counts; ago { Text($0) } }.fixedSize()
            VStack(alignment: .leading, spacing: Spacing.hair) {
                HStack(spacing: Spacing.item) { counts }
                updated
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: Spacing.hair) { counts; updated }
        }
        .font(Typography.caption)
        .foregroundStyle(palette.ink2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var updated: some View { ago { Text("\($0)更新") } }

    @ViewBuilder private func ago(_ words: @escaping (String) -> Text) -> some View {
        if modifiedAt.timeIntervalSince1970 > 0 {
            LiveText(style: SessionClock.ago(modifiedAt).live(.list), text: words).foregroundStyle(palette.ink3)
        } else {
            Text("尚未更新").foregroundStyle(palette.ink3)
        }
    }

    @ViewBuilder private var counts: some View {
        if ideaCount > 0 { Text("\(ideaCount) 灵感") }
        if openTasks > 0 { Text("\(openTasks) 未完成").accessibilityLabel(Text("\(openTasks) 个任务没做完")) }
    }
}
