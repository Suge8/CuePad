import CueStore
import SwiftUI

struct SearchFilters: View {
    @Binding var query: PaletteQuery

    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        let projects = workspace.catalog?.projects ?? []
        menu("类别", query.kind.label, on: query.kind != .all, [
            ChoiceMenu.Section(choices: PaletteQuery.Kind.allCases.map { kind in ChoiceMenu.Choice(title: .verbatim(kind.menuLabel)) { query.kind = kind } }),
        ])
        menu("项目", query.projectLabel(in: projects), on: query.project != nil, [
            ChoiceMenu.Section(choices: [ChoiceMenu.Choice(title: LocalizedStringResource("全部", table: "Menu")) { query.project = nil }]),
            ChoiceMenu.Section(choices: projects.map { project in ChoiceMenu.Choice(title: .verbatim(project.shownName)) { query.project = project.id } }),
        ])
        Button { query.withAttachments.toggle() } label: { chip(String(localized: "含附件"), nil, on: query.withAttachments) }
            .buttonStyle(PressStyle())
            .accessibilityAddTraits(query.withAttachments ? .isSelected : [])
        menu("时间", query.period.label, on: query.period != .any, [
            ChoiceMenu.Section(choices: PaletteQuery.Period.allCases.map { period in ChoiceMenu.Choice(title: .verbatim(period.menuLabel)) { query.period = period } }),
        ])
    }

    private func menu(_ name: LocalizedStringResource, _ value: String, on: Bool, _ sections: [ChoiceMenu.Section]) -> some View {
        MenuButton(sections: sections, accessibilityLabel: name, value: value) { chip(String(localized: name), value, on: on) }
    }

    private func chip(_ name: String, _ value: String?, on: Bool) -> some View {
        HStack(spacing: Spacing.tight) {
            if let value, on {
                Text(name).emphasis(.regular).foregroundStyle(palette.ink2)
                Text(value).emphasis(.bold)
            } else {
                Text(name)
            }
        }
        .chip(on: on, menu: value != nil)
    }
}

struct SearchSuggestions: View {
    @Binding var query: PaletteQuery
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader("建议").padding(.bottom, Spacing.tight)
            row(PaletteQuery.Kind.sessions.label, .session) { query.kind = .sessions }
            row(PaletteQuery.Kind.tasks.label, .task) { query.kind = .tasks }
            row(PaletteQuery.Kind.ideas.label, .idea) { query.kind = .ideas }
            row(String(localized: "含附件"), .attachment) { query.withAttachments = true }
            row(PaletteQuery.Period.week.label, .recent) { query.period = .week }
        }
    }

    private func row(_ title: String, _ icon: Icon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Spacing.item) {
                Image(icon).foregroundStyle(palette.ink2).frame(width: Self.mark).readerHidden(true)
                Text(title).font(Typography.body).foregroundStyle(palette.ink)
                Spacer(minLength: 0)
            }
            .frame(minHeight: RowMetrics.height)
            .contentShape(.rect)
        }
        .buttonStyle(.row)
    }

    private static let mark: CGFloat = 20
}

/// 结果变短时滚动位置留在原处、落到内容外面，懒加载的列表画成空白，两端都会，所以换了条件（卡片页数回到 1）就回到顶上，"显示更多"不动。
struct ResultsScroll<Content: View>: View {
    let query: PaletteQuery
    @ViewBuilder let content: Content

    private static var top: String { "top" }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView { content.id(Self.top) }
                .onChange(of: query.cards) { if query.pages == 1 { proxy.scrollTo(Self.top, anchor: .top) } }
        }
    }
}
