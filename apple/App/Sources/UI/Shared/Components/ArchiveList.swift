import CueStore
import SwiftUI

struct ArchiveList: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @State private var cards: [Card]?

    var body: some View {
        Group {
            if cards?.isEmpty == true {
                // 空态不放进列表：列表的行内边距会让纸缩进一层，和页面的边线（Mac 的标题、iPhone 的页边距）对不齐
                ScrollView {
                    EmptyState(mascot: .clean, title: "没有归档内容", message: "归档的灵感与任务会显示在这里")
                        #if os(iOS)
                        .padding(.horizontal, Spacing.block)
                        #endif
                }
            } else {
                let runs = (cards ?? []).runs { $0.projectID }
                if workspace.layout == .wide {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: Spacing.part) {
                            ForEach(runs) { run in
                                VStack(alignment: .leading, spacing: Spacing.tight) {
                                    ProjectRunHeader(project: workspace.catalog?.project(run.id), count: run.items.count)
                                    VStack(spacing: 0) { ForEach(run.items) { card in row(card) } }
                                }
                            }
                        }
                        .storedList()
                    }
                } else {
                    List {
                        ForEach(runs) { run in
                            Section {
                                ForEach(run.items) { card in row(card) }
                            } header: {
                                ProjectRunHeader(project: workspace.catalog?.project(run.id), count: run.items.count).textCase(nil)
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
        }
        .animation(Motion.fade, value: cards?.map(\.id))
        .observing(services.store, into: $cards, onError: workspace.fail) { try $0.archived() }
    }

    /// 宽屏（Mac、iPad）与回收站同一种行，手机是系统列表的行加滑动操作。
    @ViewBuilder private func row(_ card: Card) -> some View {
        if workspace.layout == .wide {
            Button { open(card) } label: {
                StoredRow(title: card.title, detail: "", stamp: card.archivedAt) {
                    CardKindMark(card: card)
                } actions: {
                    Button("恢复", icon: .restore) { workspace.perform { try await $0.unarchive(card.id) } }.help("恢复")
                }
            }
            .buttonStyle(RowOpenStyle())
            .contextMenu {
                let swipes = swipes(card)
                RowActionButtons(actions: swipes.leading + swipes.trailing, place: .menu).menuIcons()
            }
        } else {
            #if os(iOS)
            Button { open(card) } label: {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    CardKindMark(card: card).frame(width: CardKindMark.column)
                    MetaLine(spacing: Spacing.item, gap: Spacing.item) {
                        Text(card.title).foregroundStyle(palette.ink).lineLimit(1)
                    } meta: {
                        if let archivedAt = card.archivedAt {
                            Text(DateLabel.short(archivedAt)).font(Typography.meta).foregroundStyle(palette.ink3)
                        }
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .listRowBackground(palette.paper)
            .listSwipes(swipes(card))
            .contextMenu {
                let swipes = swipes(card)
                RowActionButtons(actions: swipes.leading + swipes.trailing, place: .menu).menuIcons()
            }
            #endif
        }
    }

    private func swipes(_ card: Card) -> RowSwipes {
        let id = card.id
        return RowSwipes(
            leading: [RowAction("恢复", menu: LocalizedStringResource("恢复", table: "Menu"), icon: .restore, tone: .primary) { workspace.perform { try await $0.unarchive(id) } }],
            trailing: [CardMenu.Item.trash.rowAction(on: card, in: workspace)].compactMap { $0 })
    }

    /// 归档的任务没有任务卡可开（`BubbleData.gone`）：有会话的进会话看，没有的说一声。
    private func open(_ card: Card) { if card.isTask { workspace.enter(task: card.id) } else { workspace.open(card) } }
}

struct CardKindMark: View {
    let card: Card
    @Environment(\.palette) private var palette

    static let column: CGFloat = 20

    var body: some View {
        if card.isTask {
            TaskRingView(status: card.status, size: 17).accessibilityLabel("任务")
        } else if card.isFolder {
            Image(.folder).foregroundStyle(palette.ink3).accessibilityLabel("文件夹")
        } else {
            Image(.idea).foregroundStyle(palette.ink3).accessibilityLabel("灵感")
        }
    }
}
