import CueStore
import SwiftUI

struct ProjectShelf: View {
    var paired = false
    @Environment(Workspace.self) private var workspace
    @Environment(\.dynamicTypeSize) private var typeSize

    private static var maximumWidth: CGFloat { 1080 }
    private static var columnWidth: CGFloat { 220 }

    var body: some View {
        ScrollView {
            if let projects = workspace.catalog?.projects {
                let board = workspace.lineup.board
                let waiting = Dictionary(grouping: board.ready, by: \.project).mapValues(\.count), running = Dictionary(grouping: board.advancing, by: \.project).mapValues(\.count)
                LazyVGrid(columns: columns, alignment: .leading, spacing: Spacing.group) {
                    ForEach(projects) { project in
                        ProjectListItem(project: project, waiting: waiting[project.id] ?? 0, running: running[project.id] ?? 0,
                                        openTasks: workspace.catalog?.taskCounts[project.id]?.open ?? 0)
                            .equatable()
                    }
                }
                .frame(maxWidth: Self.maximumWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
                .safeAreaPadding(.horizontal, Spacing.page)
                .safeAreaPadding(.bottom, Spacing.section)
                .animation(Motion.nudge, value: projects.map(\.id))
            }
        }
    }

    private var columns: [GridItem] {
        if typeSize >= .xxxLarge { return [GridItem(.flexible(), alignment: .topLeading)] }
        if paired { return Array(repeating: GridItem(.flexible(), spacing: Spacing.group, alignment: .topLeading), count: 2) }
        return [GridItem(.adaptive(minimum: Self.columnWidth), spacing: Spacing.group, alignment: .topLeading)]
    }
}

private struct ProjectListItem: View, Equatable {
    let project: Project
    let waiting, running, openTasks: Int
    @Environment(Workspace.self) private var workspace
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.project == rhs.project && lhs.waiting == rhs.waiting && lhs.running == rhs.running && lhs.openTasks == rhs.openTasks
    }

    var body: some View {
        #if os(macOS)
        Button { workspace.show(.project(project.id)) } label: { label }
            .buttonStyle(PressStyle(.card))
            .contextMenu { ProjectActions(project: project) }
            .help(project.shownName)
        #else
        NavigationLink(value: Route.project(project.id)) { label }
            .buttonStyle(PressStyle(.card))
            .projectActions(project, cornerRadius: Radius.sheet)
        #endif
    }

    private var label: some View {
        ProjectCard(project: project, waiting: waiting, running: running, openTasks: openTasks)
    }
}
