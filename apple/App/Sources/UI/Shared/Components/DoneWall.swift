import CueStore
import SwiftUI

/// 做完那一列从上往下的一行：一天的标题、放大的一件、并排的几张。
nonisolated struct DoneRow: Identifiable {
    enum ID: Hashable, Sendable {
        case day(Date)
        case items(UUID)
    }

    enum Content {
        case day(count: Int)
        case spread(TaskBoard.Item)
        case tiles([TaskBoard.Item])
    }

    let id: ID
    let content: Content

    /// 今天、昨天、前天……一天一段接着往下，标题上的件数同浪上那天（`DoneDays`）。`across`：一行几张；单独一页（三张）今天只有一两件时放大。
    static func rows(today: [TaskBoard.Item], earlier: [TaskBoard.Item], days counted: DoneDays, across: Int) -> [DoneRow] {
        func tiles(_ items: [TaskBoard.Item]) -> [DoneRow] {
            stride(from: 0, to: items.count, by: across).map { start in
                DoneRow(id: .items(items[start].id), content: .tiles(Array(items[start..<min(start + across, items.count)])))
            }
        }
        let calendar = Calendar.current
        let days = Dictionary(grouping: earlier) { calendar.startOfDay(for: $0.task.completedAt ?? .distantPast) }.sorted { $0.key > $1.key }
        return (across > 1 && today.count < across ? today.map { DoneRow(id: .items($0.id), content: .spread($0)) } : tiles(today))
            + days.flatMap { day, items in [DoneRow(id: .day(day), content: .day(count: counted.count(on: day) ?? items.count))] + tiles(items) }
    }
}

struct DoneWall<Tile: View>: View {
    let rows: [DoneRow]
    let across: Int
    @ViewBuilder let tile: (TaskBoard.Item, BoardTaskCard.Look) -> Tile
    @Environment(\.palette) private var palette

    var body: some View {
        // 一格里收紧、格与格拉开，近的才读成一组；一天的标题离上一天远、离自己那天近
        ForEach(rows) { row in
            switch row.content {
            case .day(let count): if case .day(let day) = row.id { head(day, count: count).slid().transition(.slidIn) }
            case .spread(let item): tile(item, .spread).padding(.bottom, Self.apart).slid().transition(.slidIn)
            case .tiles(let items): TileRow(items: items, across: across) { tile($0, .tile(alone: across == 1)) }.padding(.bottom, Self.apart).slid().transition(.slidIn)
            }
        }
    }

    private static var apart: CGFloat { Spacing.part }

    private func head(_ day: Date, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
            Text(verbatim: DoneDays.name(day)).font(across > 1 ? Typography.sectionTitle : Typography.metaBold).foregroundStyle(across > 1 ? palette.ink : palette.ink2)
            Text(count, format: .number).font(across > 1 ? Typography.secondary : Typography.meta).foregroundStyle(palette.ink3)
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        .padding(.horizontal, Spacing.tight).padding(.top, Spacing.item).padding(.bottom, Spacing.group)
    }
}

/// 墙上的一行：几张一样宽，不够一行的空着。墙按行排进页面那一个懒加载栈（`BoardColumn.cards`），不用懒加载的网格套在里面。
struct TileRow<Item: Identifiable, Tile: View>: View {
    let items: [Item]
    let across: Int
    @ViewBuilder let tile: (Item) -> Tile

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.item) {
            ForEach(items) { tile($0).frame(maxWidth: .infinity) }
            ForEach(items.count..<across, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
        }
    }
}

/// 一件做完的在墙上的样子：那张图，没有图的写 Cue 核对时的结论，结论也没有的写它的名字；底下是名字、项目与 Agent。只看一个项目时项目的位置写几点做完的。
struct DoneFace: View {
    let item: TaskBoard.Item
    let title: String
    let project: Project?
    /// 放大的：图在左、结论在右
    let spread: Bool
    /// 一行一张时：只有字的不照图的高矮留空
    let alone: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        if spread {
            HStack(alignment: .top, spacing: Spacing.group) {
                if let shot = item.shot { picture(shot).containerRelativeFrame(.horizontal) { width, _ in min(width * 0.43, 260) } }
                VStack(alignment: .leading, spacing: Spacing.tight) {
                    name(lines: 3)
                    ForEach(item.evidence.prefix(4), id: \.self) { Text(verbatim: $0.textGlyphs).font(Typography.secondary).foregroundStyle(palette.ink2).lineLimit(2) }
                    if item.shot != nil { Spacer(minLength: 0) }
                    foot
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(.rect)
        } else {
            VStack(alignment: .leading, spacing: Spacing.glyph) {
                if let shot = item.shot { picture(shot) } else { words }
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    if item.shot != nil || !item.evidence.isEmpty { name(lines: 2) }
                    foot
                }
            }
            .contentShape(.rect)
        }
    }

    private func picture(_ shot: CueShown) -> some View { BoardShot(shot: shot, group: item.id.uuidString) }

    private var words: some View {
        Text(verbatim: (item.evidence.first ?? title).textGlyphs).font(Typography.secondary).foregroundStyle(palette.ink).lineLimit(3)
            .padding(.horizontal, Spacing.group).padding(.vertical, Spacing.item)
            .modifier(WordsRoom(alone: alone))
            .background(alignment: .bottomTrailing) {
                if let project = item.project {
                    Image(ProjectGlyph.icon(project)).font(Glyph.project(alone ? 48 : 64)).foregroundStyle(palette.projectMark(project.color))
                        .rotationEffect(.degrees(-12)).offset(x: 12, y: 16).readerHidden(true)
                }
            }
            .background(palette.paperFill)
            .clipShape(.rect(cornerRadius: Radius.block))
            .overlay(RoundedRectangle(cornerRadius: Radius.block).strokeBorder(palette.hair, lineWidth: 1))
    }

    private func name(lines: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            if item.task.isPinned { BoardPin() }
            BoardCardTitle(title, lines: lines).font(spread ? Typography.body : Typography.secondary).foregroundStyle(palette.ink)
        }
    }

    private var foot: some View {
        HStack(spacing: Spacing.tight) {
            if let project {
                BoardProjectTag(project: project, marked: true)
            } else if let done = item.task.completedAt {
                Text(done, format: .dateTime.hour().minute()).font(TaskMetrics.caption).foregroundStyle(palette.ink3)
            }
            Spacer(minLength: 0)
            if let session = item.agent?.state { AgentMark(session: session, font: TaskMetrics.caption, named: false) }
        }
        .lineLimit(1)
    }
}

/// 只有字的那一格多高：与图并排时同图一样高矮；一行只有它时照字的高，至少放得下角上那个图标。
private struct WordsRoom: ViewModifier {
    let alone: Bool

    func body(content: Content) -> some View {
        if alone {
            content.frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        } else {
            Color.clear.aspectRatio(DeliverableTile.wall, contentMode: .fit).overlay(alignment: .topLeading) { content }
        }
    }
}
