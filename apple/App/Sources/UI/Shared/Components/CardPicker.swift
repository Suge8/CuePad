import CueStore
import CueText
import SwiftUI

struct CardPicker: View {
    let project: UUID?
    let pick: (Card) -> Void
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.closePanel) private var close
    @Environment(\.palette) private var palette
    @State private var text = ""
    @State private var settled = ""
    @State private var pages = 1
    @State private var data: Page?

    private static let macSize = CGSize(width: 560, height: 620)

    var body: some View {
        content
            .onAppear { if text.isEmpty { text = DebugHooks.search } }
            .onChange(of: text) { if !TextComposition.isComposing { settled = text } }
            .onChange(of: settled) { pages = 1 }
            .observing(services.store, id: Key(text: settled, pages: pages), into: $data, onError: workspace.fail) {
                [project, settled, pages] store in
                try Page.read(text: settled, project: project, limit: PaletteQuery.pageSize * pages, from: store)
            }
    }

    #if os(iOS)
    private var content: some View {
        NavigationStack {
            list
                .scrollDismissesKeyboard(.immediately)
                .navigationTitle(Self.title)
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: Self.prompt)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭", icon: .close, role: .cancel) { close() } }
                }
        }
        .presentationDetents([.medium, .large])
    }
    #else
    private var content: some View {
        VStack(spacing: 0) {
            PanelHeader(Self.title)
            PanelSearchField(prompt: Self.prompt, text: $text).padding(.top, Spacing.block)
            list
        }
        .padding(.top, Spacing.block)
        .frame(width: Self.macSize.width).frame(maxHeight: Self.macSize.height)
    }
    #endif

    private static let title = String(localized: "灵感或任务")
    private static let prompt = String(localized: "搜索灵感与任务")

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let data {
                    if data.shown == 0, !settled.isEmpty { EmptyState.noMatch(settled) }
                    if !data.pins.isEmpty {
                        header("已置顶", project: nil)
                        rows(data.pins)
                    }
                    if !data.own.isEmpty {
                        let own = project.flatMap { workspace.catalog?.project($0) }
                        header(own.map { .verbatim($0.shownName) } ?? "本项目", project: own)
                        rows(data.own)
                        if !data.rest.isEmpty { header("其他", project: nil) }
                    }
                    rows(data.rest, showsProject: true)
                    if data.total > data.shown {
                        Button(CountCopy.more(data.total - data.shown)) { pages += 1 }.frame(maxWidth: .infinity).padding()
                    }
                }
            }
            .padding(.horizontal, Spacing.block).padding(.bottom, Spacing.section)
        }
        #if os(iOS)
        .background(palette.desk)
        #endif
    }

    private func rows(_ entries: [CardEntry], showsProject: Bool = false) -> some View {
        ForEach(entries) { entry in
            CardRow(
                entry: entry, project: showsProject && project == nil ? .some(workspace.catalog?.project(entry.card.projectID)) : nil,
                highlight: settled, pick: { card in
                    pick(card)
                    close()
                })
        }
    }

    private func header(_ title: LocalizedStringResource, project: Project?) -> some View {
        HStack(spacing: Spacing.glyph) {
            if let project { ProjectGlyph(project: project, size: 12) }
            SectionHeader(title)
        }
        .padding(.top, Spacing.block).padding(.bottom, Spacing.tight)
    }

    private struct Key: Equatable {
        var text: String
        var pages: Int
    }

    nonisolated struct Page: Sendable, Equatable {
        var pins: [CardEntry] = []
        var own: [CardEntry]
        var rest: [CardEntry]
        var total: Int
        var shown: Int { pins.count + own.count + rest.count }

        static func read(text: String, project: UUID?, limit: Int, from store: isolated CueStore) throws -> Page {
            let all = try store.search(SearchQuery(text: text, folders: false), limit: limit)
            guard let project else { return Page(own: [], rest: all.cards.map(CardEntry.init), total: all.totalCards) }
            let own = try store.search(SearchQuery(text: text, projects: [project], folders: false), limit: limit).cards
            let rest = all.cards.filter { $0.projectID != project }
            return Page(
                pins: own.filter(\.isPinned).map(CardEntry.init), own: own.filter { !$0.isPinned }.map(CardEntry.init),
                rest: rest.map(CardEntry.init), total: all.totalCards)
        }
    }
}

nonisolated struct CardEntry: Identifiable, Sendable, Equatable {
    let card: Card
    let text: CardText
    var id: UUID { card.id }

    init(_ card: Card) {
        self.card = card
        var text = CardText(card.body)
        text.title = text.title.textGlyphs
        text.preview = text.preview.textGlyphs
        self.text = text
    }
}

struct CardRow: View {
    let entry: CardEntry
    var project: Project??
    var highlight = ""
    var pick: ((Card) -> Void)?
    @Environment(\.palette) private var palette
    @Environment(Workspace.self) private var workspace
    #if os(iOS)
    @Environment(\.zoomNamespace) private var zoom
    #endif
    private static let ring: CGFloat = 18

    var body: some View {
        if let pick {
            Button { pick(entry.card) } label: { row }.buttonStyle(.row)
        } else {
            #if os(iOS)
            if entry.card.isTask || entry.card.isFolder {
                Button { workspace.open(entry.card, grows: true) } label: { row }
                    .buttonStyle(.row)
                    .zoomSource(entry.card.id, in: zoom, on: palette.desk)
                    .contextMenu { CardActions(card: entry.card) }
            } else {
                NavigationLink(value: Route.card(entry.card.id)) { row }
                    .buttonStyle(.row)
                    .zoomSource(entry.card.id, in: zoom)
                    .contextMenu { CardActions(card: entry.card) }
            }
            #endif
        }
    }

    private var row: some View {
        let card = entry.card, text = entry.text
        return HStack(alignment: .top, spacing: Spacing.group) {
          HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
            Group {
                if card.isTask { TaskRingView(status: card.status, size: Self.ring) } else { Image(card.isFolder ? .folder : .idea).font(Glyph.small).foregroundStyle(palette.ink3) }
            }
            .frame(width: Self.ring).readerHidden(true)
            VStack(alignment: .leading, spacing: Spacing.tight) {
                MetaLine(spacing: Spacing.item, gap: 0) {
                    Text(marked(text.label)).font(Typography.bodyStrong).foregroundStyle(palette.ink).lineLimit(2)
                } meta: {
                    HStack(spacing: Spacing.item) {
                        if let folder = workspace.catalog?.folders.holding(card) { FolderMark(folder: folder) }
                        if text.files > 0 { AttachmentMark(count: text.files) }
                        Text(DateLabel.short(card.edited))
                    }
                    .font(Typography.caption).foregroundStyle(palette.ink3)
                }
                let preview = highlight.isEmpty ? text.preview : CueSummary.snippet(card.body, matching: terms).textGlyphs
                if !preview.isEmpty {
                    Text(marked(preview)).font(Typography.secondary).foregroundStyle(palette.ink2).lineLimit(2)
                }
                if let project {
                    HStack(spacing: Spacing.tight) {
                        ProjectGlyph(project: project, size: 10)
                        Text(project?.shownName ?? "")
                    }
                    .font(Typography.caption).foregroundStyle(palette.ink3).padding(.top, Spacing.hair)
                }
            }
            .multilineTextAlignment(.leading)
          }
            Spacer(minLength: 0)
            if let image = text.images.first {
                Thumbnail(hash: image, height: 64, cornerRadius: Radius.chip).frame(width: 80)
            }
        }
        .padding(.vertical, Spacing.item)
        .frame(maxWidth: .infinity, minHeight: RowMetrics.height, alignment: .leading)
        .contentShape(.rect)
    }

    private var terms: [String] { highlight.split(whereSeparator: \.isWhitespace).map(String.init) }

    private func marked(_ string: String) -> AttributedString {
        Highlight.matches(string, highlight, base: VariableText.styled(string, palette))
    }
}

/// 一行灵感放在哪个文件夹里。
struct FolderMark: View {
    let folder: IdeaFolder

    var body: some View {
        Label { Text(verbatim: folder.name).lineLimit(1) } icon: { Image(.folder) }.labelStyle(.titleAndIcon)
            .accessibilityElement(children: .ignore).accessibilityLabel("在文件夹「\(folder.name)」里")
    }
}

nonisolated extension String {
    /// ↩ ↪ 这类箭头在 iOS 上默认画成彩色 emoji 按键：加文字样式选择符，按普通字形显示。
    var textGlyphs: String {
        guard contains(where: { Self.emojiDefaulted.contains($0) }) else { return self }
        return String(flatMap { Self.emojiDefaulted.contains($0) ? [$0, "\u{FE0E}"] : [$0] })
    }

    private static let emojiDefaulted: Set<Character> = ["↩", "↪", "⤴", "⤵", "↔", "↕"]
}

#if os(iOS)
/// SwiftUI 的搜索框不报告输入法是否在组字，问第一响应者。
enum TextComposition {
    static var isComposing: Bool {
        let probe = FirstResponderProbe()
        UIApplication.shared.sendAction(#selector(UIResponder.cuepadReportFirstResponder(_:)), to: nil, from: probe, for: nil)
        return (probe.responder as? UITextInput)?.markedTextRange != nil
    }
}

private final class FirstResponderProbe: NSObject {
    weak var responder: UIResponder?
}

extension UIResponder {
    @objc fileprivate func cuepadReportFirstResponder(_ sender: Any) {
        (sender as? FirstResponderProbe)?.responder = self
    }
}
#endif
