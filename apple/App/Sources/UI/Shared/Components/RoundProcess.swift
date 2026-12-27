import CueStore
import SwiftUI

/// 一轮的过程：顶上一行写做了多少（用了多久写在这一轮末尾那一排，`roundBar`）；中途说的话照回答的样子连着往下排，不夹工具行。
/// 点开那一行，两句话之间做的步骤在原处插回，先后一目了然。做完的一轮摆在回答上面；在跑的一轮接在对话末尾，
/// Mac 上正在说的那句（`draft`）跟在最后。只往末尾长：正在说的那句落进过程、回答落进对话都在原处换下，不挪位置。
/// 一轮里最新的那段话与前面说过的隔开一档（`apart`）：做完的是回答，在跑的是正在说的或刚说完的那句。
/// 隔开的总是最新那段，它落进过程、落成回答时间距不变，读着的那段不跳。
/// 开没开记在对话那一层（`RoundFolds`），按这一轮各项的身份认（`Chat.keys`）：在跑那块与回答那块有共同的项就是同一轮，
/// 收尾时升成回答的那句话从过程里拿走也认得出，在跑时点开的，回答落下后照样开着
/// 一份回答写过几稿的，写前几稿的那几段（`earlier`）也是这份过程的：收着时只算进顶上那一行，点开从头排起。
/// 一步都没有的没有那一行可点，就不收：那几段中途说的话照平常摆着
struct RoundProcess: View {
    let tools: ChatMessage.Tools?
    var earlier: [Stretch] = []
    var draft: String?
    var speaking = false
    let session: SessionState
    var message: UUID?
    var fadesIn = true
    @Environment(\.palette) private var palette
    @Environment(\.roundFolds) private var folds
    @State private var flippedHere = false

    /// 写出一稿的那一段：步骤记在那一稿自己的那条回复上，点开一步按它取详情
    struct Stretch: Identifiable {
        let id: UUID
        let tools: ChatMessage.Tools
    }

    private var stretches: [ChatMessage.Tools] { earlier.map(\.tools) + [tools].compactMap(\.self) }

    private var fold: Binding<Bool> {
        let preset = DebugHooks.toolsOpen, round = Set(stretches.flatMap(Chat.keys))
        guard !round.isEmpty, let folds else { return Binding { preset != flippedHere } set: { flippedHere = $0 != preset } }
        return folds.open(round)
    }

    var body: some View {
        let items = tools?.items ?? [], past = earlier.filter { !$0.tools.items.isEmpty }, process = Chat.process(stretches)
        let foldable = stretches.contains { $0.items.contains { $0.kind != .said } }, open = !foldable || fold.wrappedValue
        let said = items.indices.filter { items[$0].kind == .said }
        let newest = message == nil && draft == nil && said.count > 1 ? said.last : nil
        if process != nil || !past.isEmpty || !said.isEmpty || draft != nil {
            VStack(alignment: .leading, spacing: Spacing.item) {
                if let process { summary(process, open: foldable ? open : nil) }
                if open, !past.isEmpty {
                    VStack(alignment: .leading, spacing: Spacing.item) {
                        ForEach(past) { passage($0.tools.items, of: $0.id, open: true) }
                    }
                    .transition(.opacity)
                }
                passage(items, of: message, open: open, lastSaid: message == nil ? said.last : nil, newest: newest)
                if let draft {
                    MarkdownText(source: draft, reveal: speaking ? .speaking : .landed).equatable()
                        .padding(.top, said.isEmpty || message != nil ? 0 : Self.apart)
                        .transition(.asymmetric(insertion: .entry, removal: .identity))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(Motion.nudge, value: newest)
        }
    }

    private func passage(_ items: [ChatMessage.Tools.Item], of reply: UUID?, open: Bool, lastSaid: Int? = nil, newest: Int? = nil) -> some View {
        ForEach(Chat.parts(items).filter { if case .steps = $0 { open } else { true } }) { part in
            switch part {
            case .said(let index):
                SaidText(text: items[index].target, session: MessageSession(session), reveal: index == lastSaid ? .newest : .landed)
                    .equatable()
                    .padding(.top, index == newest ? Self.apart : 0)
                    .transition(fadesIn ? .entry : .identity)
            case .steps(let range): NoteThread { list(items[range], of: reply) }.transition(.opacity)
            }
        }
    }

    /// `open` 为空：没有步骤可点开
    @ViewBuilder private func summary(_ process: Chat.Process, open: Bool?) -> some View {
        if !process.spoken.isEmpty {
            let images = (open == true ? ChatMessage.Tools(items: stretches.flatMap(\.items)) : tools)?.images ?? []
            Fold(open: fold, toggles: open != nil) {
                header(process, open: open)
                    .accessibilityElement(children: .ignore).accessibilityLabel(process.spoken.spoken)
                    #if os(macOS)
                    .help(process.spoken.visible)
                    #endif
            } content: {
                if !images.isEmpty {
                    NoteThread {
                        ChatImages(hashes: images, edge: .leading, side: Self.imageSide, columns: Self.imageColumns, collapsed: open != true)
                            .padding(.vertical, Spacing.hair)
                    }
                }
            }
        }
        if let recached = process.recached {
            NoteLine { Image(.failure).foregroundStyle(palette.waiting) } label: { Text(recached).foregroundStyle(palette.ink3) }
        }
    }

    static let apart = Spacing.block - Spacing.item

    private static let imageSide: CGFloat = 64
    private static let imageColumns = 4...4

    private func header(_ process: Chat.Process, open: Bool?) -> some View {
        NoteLine(open: open) {
            Image(.tool).imageScale(.small)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                ForEach(process.counts, id: \.kind) { count in
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.hair) {
                        Image(Self.icon(count.kind)).font(Typography.caption2)
                        Text(verbatim: "\(count.count)").rolling(.numericText(value: Double(count.count)))
                    }
                    .fixedSize().foregroundStyle(palette.ink3).transition(.opacity)
                }
                if let steps = process.steps { Text(steps).fixedSize().foregroundStyle(palette.ink3).rolling() }
            }
            .animation(Motion.nudge, value: process.counts.map(\.count))
            .animation(Motion.nudge, value: process.steps)
        }
    }

    private func list(_ items: ArraySlice<ChatMessage.Tools.Item>, of reply: UUID?) -> some View {
        ForEach(Chat.rows(items, settled: reply != nil), id: \.self) { row in
            switch row {
            case .step(let index): StepRow(item: items[index], session: session, message: reply, index: index).id(items[index].calls?.first)
            case .looks(let range): LooksRow(range: range, items: items, session: session, message: reply)
            }
        }
    }

    static func icon(_ kind: ChatMessage.Tools.Kind) -> Icon {
        switch kind {
        case .edit: .editFile
        case .command: .terminal
        case .read: .looked
        case .search: .search
        case .said: .said
        case .other, .talk, .start, .add, .done, .stop, .ask, .leave, .schedule: .tool
        }
    }
}

struct SaidText: View, Equatable {
    let text: String
    let session: MessageSession
    let reveal: RevealRole

    var body: some View {
        MarkdownText(source: text, reveal: reveal).equatable()
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .contextMenu { MessageActions(text: text, kind: .reply, session: session) }
    }
}

private struct LooksRow: View {
    let range: Range<Int>
    let items: ArraySlice<ChatMessage.Tools.Item>
    let session: SessionState
    let message: UUID?
    @Environment(\.palette) private var palette
    @State private var open = false

    var body: some View {
        let looks = items[range], counts = Chat.looks(looks), failed = looks.count(where: \.failed)
        Fold(open: $open) {
            ToolRow(
                icon: RoundProcess.icon(counts.max { $0.count < $1.count }?.kind ?? .other),
                target: Text(Dotted(counts.map(\.spoken)).visible).font(Typography.caption), truncation: .tail
            ) {
                if failed > 0 { Text("\(failed) 失败").font(Typography.caption).foregroundStyle(palette.failure).fixedSize() }
                StepTime(took: Chat.took(looks))
                DisclosureChevron(open: open)
            }
            .contentShape(.rect)
        } content: {
            if open {
                NoteThread {
                    ForEach(Array(range), id: \.self) { index in StepRow(item: items[index], session: session, message: message, index: index).id(items[index].calls?.first) }
                }
            }
        }
    }
}

@MainActor @Observable
final class RoundFolds {
    private var flipped: Set<String> = []

    func open(_ keys: Set<String>) -> Binding<Bool> {
        let preset = DebugHooks.toolsOpen
        return Binding { preset == self.flipped.isDisjoint(with: keys) } set: { open in
            if open != preset { self.flipped.formUnion(keys) } else { self.flipped.subtract(keys) }
        }
    }

    func unfolded(_ tools: ChatMessage.Tools?) -> Bool {
        let round = Chat.keys(tools)
        return !round.isEmpty && open(round).wrappedValue
    }
}

extension EnvironmentValues {
    @Entry var roundFolds: RoundFolds?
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
                    StateDot(shown: SessionShown(status: .working(.tool)), side: 10)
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
