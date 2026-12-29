import CueStore
import SwiftUI

struct CardActions: View {
    let card: Card
    var adding: CardMenu.Item?
    var session: SessionState?
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let sections = CardMenu.sections(for: card, at: workspace.place(of: card), adding: adding)
        Group {
            if let session { Section { OpenSessionBeside(session: session); HandoffButton(session: session) } }
            ForEach(sections.indices, id: \.self) { index in
                Section { ForEach(sections[index], id: \.self, content: item) }
            }
        }
        .menuIcons()
    }

    @ViewBuilder private func item(_ item: CardMenu.Item) -> some View {
        switch item {
        case .move: moveMenu
        default:
            if let run = item.run(on: card, in: workspace) {
                Button(item.menuTitle, icon: item.icon, role: item.tone == .destructive ? .destructive : nil, action: run)
            }
        }
    }

    @ViewBuilder private var moveMenu: some View {
        if card.isFolder {
            Menu(LocalizedStringResource("移到项目", table: "Menu"), icon: CardMenu.Item.move.icon) { MoveProjects(cards: [card.id], from: card.projectID) }
        } else {
            Menu(CardMenu.Item.move.menuTitle, icon: CardMenu.Item.move.icon) {
                MoveItems(ideas: [card.id], project: card.projectID, folder: workspace.catalog?.folders.holding(card))
            }
        }
    }
}

/// 「移到」里灵感的去处：上面是这个项目的文件夹，下面是别的项目。`moved` 在点了去处之后调。
struct MoveItems: View {
    let ideas: [UUID]
    let project: UUID
    let folder: IdeaFolder?
    var moved: () -> Void = {}
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Section {
            if folder != nil {
                Button(LocalizedStringResource("移出文件夹", table: "Menu"), icon: .outdent) { move(to: .top(project: project)) }
            }
            ForEach(workspace.catalog?.folders(in: project) ?? []) { target in
                Button(target.name, icon: .folder) { move(to: .folder(target.id)) }.disabled(target.id == folder?.id)
            }
            Button(LocalizedStringResource("新建文件夹…", table: "Menu"), icon: .add) {
                workspace.folderForm = FolderForm(ask: .create(project: project, holding: ideas))
                moved()
            }
        }
        .menuIcons()
        Section { MoveProjects(cards: ideas, from: project, moved: moved) } header: { Text(LocalizedStringResource("项目", table: "Menu")) }
    }

    private func move(to slot: CardSlot) {
        workspace.move(ideas, to: slot)
        moved()
    }
}

struct MoveProjects: View {
    let cards: [UUID]
    let from: UUID
    var moved: () -> Void = {}
    @Environment(Workspace.self) private var workspace

    var body: some View {
        ForEach((workspace.catalog?.projects ?? []).filter { $0.id != from }) { project in
            Button(project.shownName) {
                workspace.move(cards, to: .top(project: project.id))
                moved()
            }
        }
    }
}

extension CardMenu.Item {
    var title: LocalizedStringResource {
        switch self {
        case .complete: "完成"
        case .reopen: "重新打开"
        case .move: "移到"
        case .archive: "归档"
        case .unarchive: "恢复"
        case .rename: "重命名"
        case .pin: "置顶"
        case .unpin: "取消置顶"
        case .copy: "复制"
        case .trash: "删除"
        case .select: "选择"
        case .indent: "缩进"
        case .outdent: "反缩进"
        case .more: "更多"
        case .later: "稍后"
        case .ready: "移回等你"
        case .toTodo: "移回待办"
        }
    }

    var menuTitle: LocalizedStringResource {
        switch self {
        case .complete: LocalizedStringResource("完成", table: "Menu")
        case .reopen: LocalizedStringResource("重新打开", table: "Menu")
        case .move: LocalizedStringResource("移到", table: "Menu")
        case .archive: LocalizedStringResource("归档", table: "Menu")
        case .unarchive: LocalizedStringResource("恢复", table: "Menu")
        case .rename: LocalizedStringResource("重命名…", table: "Menu")
        case .pin: LocalizedStringResource("置顶", table: "Menu")
        case .unpin: LocalizedStringResource("取消置顶", table: "Menu")
        case .copy: LocalizedStringResource("复制", table: "Menu")
        case .trash: LocalizedStringResource("删除", table: "Menu")
        case .select: LocalizedStringResource("选择", table: "Menu")
        case .indent: LocalizedStringResource("缩进", table: "Menu")
        case .outdent: LocalizedStringResource("反缩进", table: "Menu")
        case .more: LocalizedStringResource("更多", table: "Menu")
        case .later: LocalizedStringResource("稍后", table: "Menu")
        case .ready: LocalizedStringResource("移回等你", table: "Menu")
        case .toTodo: LocalizedStringResource("移回待办", table: "Menu")
        }
    }

    var icon: Icon {
        switch self {
        case .complete: .complete
        case .reopen: .reopen
        case .move: .folder
        case .archive: .archive
        case .unarchive: .restore
        case .rename: .rename
        case .pin: .pin
        case .unpin: .unpin
        case .copy: .copy
        case .trash: .trash
        case .select: .complete
        case .indent: .indent
        case .outdent: .outdent
        case .more: .more
        case .later: .recent
        case .ready: .waiting
        case .toTodo: .task
        }
    }

    var tone: ActionTone {
        switch self {
        case .trash: .destructive
        case .more: .quiet
        default: .neutral
        }
    }
}

extension CardMenu.Item {
    func run(on card: Card, in workspace: Workspace, structure: TaskStructure? = nil) -> (() -> Void)? {
        let id = card.id
        switch self {
        case .complete: return { workspace.attempt { try await workspace.confirmComplete(id) } }
        case .reopen: return { workspace.attempt { try await workspace.reopen(id) } }
        case .archive: return { workspace.attempt { try await workspace.archive(id) } }
        case .unarchive: return { workspace.perform { try await $0.unarchive(id) } }
        case .rename: return IdeaFolder(card).map { folder in { workspace.folderForm = FolderForm(ask: .rename(folder)) } }
        case .pin, .unpin:
            let pinned = self == .pin
            return { workspace.setPinned(id, pinned) }
        case .copy: return { workspace.copy(card.handout) }
        case .later: return { workspace.setLater(id, true) }
        case .ready: return { workspace.setLater(id, false) }
        case .toTodo: return { workspace.attempt { try await workspace.returnToTodo(id) } }
        case .trash: return { workspace.attempt { try await workspace.trash(id) } }
        case .select:
            #if os(macOS)
            return { workspace.presses.toggle(id) }
            #else
            return nil
            #endif
        case .indent: return structure?.indent
        case .outdent: return structure?.outdent
        case .more:
            #if os(iOS)
            return {
                workspace.moreCard = CardMoreRequest(card: card, source: workspace.press.source)
            }
            #else
            return nil
            #endif
        case .move: return nil
        }
    }

    func rowAction(on card: Card, in workspace: Workspace, structure: TaskStructure? = nil) -> RowAction? {
        run(on: card, in: workspace, structure: structure).map { RowAction(title, menu: menuTitle, icon: icon, tone: tone, run: $0) }
    }
}

extension RowSwipes {
    static func card(_ card: Card, workspace: Workspace, structure: TaskStructure? = nil) -> RowSwipes {
        let swipes = CardMenu.swipes(for: card, indent: structure?.indent != nil)
        let action = { (item: CardMenu.Item) in item.rowAction(on: card, in: workspace, structure: structure) }
        return RowSwipes(leading: swipes.leading.compactMap(action), trailing: swipes.trailing.compactMap(action))
    }
}
