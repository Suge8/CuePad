import CueStore
import CueText
import SwiftUI

/// 一轮的过程，收在回答上面的一行里。
/// 做完的一轮，回答前面的一切都在里面（步骤、中途说的话、先前的回复、子代理交回），行上只写用了多久：它是唯一每次都准的一个数，
/// 改了几个文件数不准，Agent 常用命令改。点开按先后排开，一条竖线连到底，线断了就是回答。
/// 在跑的一轮接在对话末尾，说的话照回答的样子摆在外面（`spoken`）、只收步骤，行上写做了几步；点开那一行，两句话之间的步骤在原处插回。
/// Mac 上正在说的那句（`draft`）跟在最后。只往末尾长：正在说的那句落进过程、回答落进对话都在原处换下，不挪位置。
/// 他看着做完的那一轮照在跑时那样摆着，离开再回来才收（`ChatDerived`）。
/// 外面最新的那段话与前面说过的隔开一档（`apart`）：做完的是回答，在跑的是正在说的或刚说完的那句。
/// 隔开的总是最新那段，它落进过程、落成回答时间距不变，读着的那段不跳。
/// 开没开记在对话那一层（`ChatFolds`），按这一轮各项的身份认（`Chat.keys`）：在跑那块与回答那块有共同的项就是同一轮，在跑时点开的，回答落下后照样开着
struct RoundProcess: View {
    let tools: ChatMessage.Tools?
    var past: [ChatEntry] = []
    var notes: [ReplyNote] = []
    var spoken = true
    var took: TimeInterval?
    var draft: String?
    var speaking = false
    let session: SessionState
    var message: UUID?
    var fadesIn = true
    @Environment(\.palette) private var palette
    @Environment(\.chatFolds) private var folds
    @Environment(\.chatAnchor) private var anchor

    var body: some View {
        let items = tools?.items ?? [], steps = tools?.steps ?? 0, says = tools?.lastSaid != nil
        let holds = steps > 0 || !past.isEmpty || says && !spoken, recached = tools?.cache?.recached
        if holds || recached != nil || says || draft != nil {
            let open = folds!.open(Chat.keys(tools).union(message.map { [$0.uuidString] } ?? []))
            RecordingStack(spacing: Spacing.item, laid: { [anchor] placed, _ in
                for (subview, top, _) in placed { if let spoken = subview[ChatSpoken.self] { anchor?.speaks(spoken, at: top) } }
            }) {
                if holds { line(took.map { String(localized: "用时 \(SessionClock.took($0))") } ?? String(localized: "共 \(steps) 步"), open: open) }
                if let recached { RecachedNote(tokens: recached) }
                if spoken { outside(items, open: open.wrappedValue) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func line(_ title: String, open: Binding<Bool>) -> some View {
        Fold(open: open) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.glyph) {
                Text(verbatim: title).rolling().animation(Motion.glide, value: title)
                DisclosureChevron(open: open.wrappedValue)
            }
            .font(Typography.caption).foregroundStyle(palette.ink3)
            .frame(minHeight: Note.lineHeight)
            .contentShape(.rect)
        } content: {
            if spoken, let images = tools?.images, !images.isEmpty { NoteThread { StepImages(hashes: images, collapsed: !open.wrappedValue) } }
            if open.wrappedValue, !spoken || !past.isEmpty {
                NoteThread {
                    ForEach(past) { entry in PastRow(entry: entry, notes: notes.filter { $0.entry == entry.id }, session: session) }
                    if !spoken, let items = tools?.items {
                        let beats = Chat.beats(items)
                        ForEach(beats) { BeatRow(beat: $0, items: items, session: session, message: message, alone: beats.count == 1 && past.isEmpty) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func outside(_ items: [ChatMessage.Tools.Item], open: Bool) -> some View {
        let said = items.indices.filter { items[$0].kind == .said }
        let newest = message == nil && draft == nil && said.count > 1 ? said.last : nil
        Group {
            ForEach(Chat.beats(items)) { beat in
                if let index = beat.said {
                    SaidText(text: items[index].target, spoken: items[index].record, session: MessageSession(session), reveal: message == nil && index == said.last ? .newest : .landed)
                        .equatable()
                        .padding(.top, index == newest ? Self.apart : 0)
                        .id(items[index].record.map(AnyHashable.init) ?? AnyHashable(index))
                        .transition(fadesIn ? .entry : .identity)
                        .layoutValue(key: ChatSpoken.self, value: message == nil && index == said.last ? items[index].record : nil)
                }
                if open, !beat.steps.isEmpty { NoteThread { StepList(items: items[beat.steps], session: session, message: message) } }
            }
            if let draft {
                MarkdownText(source: draft, spoken: session.id, reveal: speaking ? .speaking : .landed).equatable()
                    .padding(.top, said.isEmpty || message != nil ? 0 : Self.apart)
                    .transition(.asymmetric(insertion: .entry, removal: .identity))
            }
        }
        .animation(Motion.glide, value: newest)
    }

    static let apart = Spacing.block - Spacing.item
    /// 中途说的话还摆在回答前面时，从头看回答，上面露出它末尾的这么一截
    static let lead = Note.lineHeight + Spacing.item

    static func icon(_ kind: ChatMessage.Tools.Kind) -> Icon {
        switch kind {
        case .edit: .editFile
        case .command: .terminal
        case .read: .looked
        case .search: .search
        case .said: .said
        case .talk: .cue
        case .other, .start, .add, .done, .stop, .ask, .leave, .schedule: .tool
        }
    }
}

struct SaidText: View, Equatable {
    let text: String
    let spoken: UUID?
    var notes: [ReplyNote] = []
    let session: MessageSession
    let reveal: RevealRole

    var body: some View {
        MarkdownText(source: text, spoken: spoken, notes: notes, reveal: reveal).equatable()
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            // 上下带一截空白一起抬：长按抬起的这块系统裁成圆角，照字的框裁的话，首尾两行靠边的字各缺一角
            .padding(.vertical, Spacing.item)
            .contextMenu { MessageActions(text: text, kind: .reply, session: session) }
            .padding(.vertical, -Spacing.item)
    }
}

private struct RecachedNote: View {
    let tokens: Int
    @Environment(\.palette) private var palette

    var body: some View {
        NoteLine { Image(.failure).foregroundStyle(palette.waiting) } label: { Text(verbatim: String(localized: "缓存已过期，重读 \(CueContext.tokens(tokens))")).foregroundStyle(palette.ink3) }
    }
}

/// 过程里排在回答前面的一条。先前的回复同外面一个样：它自己的过程一行，它说的一段（露三行，点开是全文，手机上照样长按选字、批注）。
private struct PastRow: View {
    let entry: ChatEntry
    let notes: [ReplyNote]
    let session: SessionState
    @Environment(\.palette) private var palette
    @State private var open = false

    var body: some View {
        switch entry.role {
        case .pi:
            let tools = entry.tools?.value
            RoundProcess(tools: tools, spoken: tools?.steps == 0, session: session, message: entry.id)
            Fold(open: $open) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    if !open { SaidRow(text: entry.text, session: MessageSession(session), lines: 3) }
                    Spacer(minLength: 0)
                    if let at = entry.at { Text(verbatim: ChatTime.stamp(at)).font(Typography.caption).foregroundStyle(palette.ink3).fixedSize() }
                    DisclosureChevron(open: open)
                }
                .contentShape(.rect)
            } content: {
                if open {
                    #if os(iOS)
                    MarkdownText(source: entry.text, spoken: entry.id, notes: notes).equatable().environment(\.passageEntry, entry.id)
                    #else
                    SaidText(text: entry.text, spoken: entry.id, notes: notes, session: MessageSession(session), reveal: .landed).equatable()
                    #endif
                }
            }
        case .machine: MachineCards(text: entry.text).transition(.entry)
        case .notice(let notice): NoteLine(icon: notice.icon) { Text(verbatim: notice.label) }
        case .user, .answer, .outgoing, .call, .finished: EmptyView()
        }
    }
}

/// 过程里的一段话。中途随口说的都短，全文摆着；整段的回复只露头几行、墨重一档，一长串里找得到。
private struct SaidRow: View {
    let text: String
    let session: MessageSession
    var lines: Int?
    @Environment(\.palette) private var palette

    var body: some View {
        Text(verbatim: MarkdownBlock.plainText(text)).lineLimit(lines)
            .font(Typography.secondary).lineSpacing(Typography.lineSpacing).foregroundStyle(lines == nil ? palette.ink2 : palette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, Spacing.tight)
            .contextMenu { MessageActions(text: text, kind: .reply, session: session) }
    }
}

/// 过程里的一拍一行：它说的那句，接着做的几步收在里面；没说就做的写各做了几样。看过的图跟着它走。
/// `alone`：这一轮一句话都没说，只有这几步，直接逐条列出，不再收一层。
private struct BeatRow: View {
    let beat: Chat.Beat
    let items: [ChatMessage.Tools.Item]
    let session: SessionState
    let message: UUID?
    let alone: Bool
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @State private var open = false

    var body: some View {
        row
        if let said = beat.said, let spoken = items[said].record {
            let works = WorkReference.all(in: items[said].target)
            if !works.isEmpty { WrittenWorks(works: works, among: works, spoken: spoken, tallest: WorkGroup.past) }
        }
    }

    @ViewBuilder private var row: some View {
        let steps = items[beat.steps], images = ChatMessage.Tools(items: Array(steps)).images
        if beat.said == nil, alone || steps.count == 1 {
            if !images.isEmpty { StepImages(hashes: images, collapsed: false) }
            StepList(items: steps, session: session, message: message)
        } else if let said = beat.said, steps.isEmpty {
            SaidRow(text: items[said].target, session: MessageSession(session)).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Fold(open: $open) {
                if let said = beat.said {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                        SaidRow(text: items[said].target, session: MessageSession(session))
                        Spacer(minLength: 0)
                        ending(steps)
                    }
                    .contentShape(.rect)
                } else {
                    let counts = Chat.counts(steps, cue: workspace.cue.name)
                    ToolRow(
                        icon: RoundProcess.icon(counts.first?.kind ?? .other), target: Text(Dotted(counts.map(\.spoken)).visible).font(Typography.caption), truncation: .tail
                    ) { ending(steps) }
                    .contentShape(.rect)
                }
            } content: {
                if !images.isEmpty { StepImages(hashes: images, collapsed: !open) }
                if open { NoteThread { StepList(items: steps, session: session, message: message) } }
            }
        }
    }

    @ViewBuilder private func ending(_ steps: ArraySlice<ChatMessage.Tools.Item>) -> some View {
        let failed = steps.count(where: \.failed)
        if failed > 0 { Text("\(failed) 失败").font(Typography.caption).foregroundStyle(palette.failure).fixedSize() }
        StepTime(took: Chat.took(steps))
        DisclosureChevron(open: open)
    }
}

private struct StepList: View {
    let items: ArraySlice<ChatMessage.Tools.Item>
    let session: SessionState
    let message: UUID?

    var body: some View {
        ForEach(items.indices, id: \.self) { StepRow(item: items[$0], session: session, message: message, index: $0).id(items[$0].calls?.first) }
    }
}

private struct StepImages: View {
    let hashes: [String]
    let collapsed: Bool

    var body: some View {
        ChatImages(hashes: hashes, edge: .leading, side: 64, columns: 4...4, collapsed: collapsed).padding(.vertical, Spacing.hair)
    }
}

extension View {
    func accessibilityExpanded(_ open: Bool?) -> some View {
        accessibilityValue(open.map { $0 ? Text("已展开") : Text("已收起") } ?? Text(verbatim: ""))
    }
}

struct ToolRow<Status: View>: View {
    let icon: Icon
    let target: Text
    let truncation: Text.TruncationMode
    var running = false
    var wraps = false
    @ViewBuilder let status: Status
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Note.spacing) {
            Group {
                if running {
                    StateSign(shown: SessionShown(status: .working(.tool)), side: 12)
                } else {
                    Image(icon).font(Typography.caption2).foregroundStyle(palette.ink3).readerHidden(true)
                }
            }
            .noteGlyph()
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    target.font(Typography.codeNote).foregroundStyle(palette.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                    status
                }
            } else {
                target.font(Typography.codeNote).foregroundStyle(palette.ink3)
                    .lineLimit(wraps ? nil : 1).truncationMode(truncation)
                Spacer(minLength: Spacing.tight)
                status
            }
        }
        .accessibilityElement(children: .combine)
    }
}
