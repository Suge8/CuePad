import CueStore
import SwiftUI

/// 一轮的过程：顶上一行写这一轮用了多久、做了多少；中途说的话照回答的样子连着往下排，不夹工具行。
/// 点开那一行，两句话之间做的步骤在原处插回，先后一目了然。做完的一轮摆在回答上面；在跑的一轮接在对话末尾，
/// Mac 上正在说的那句（`draft`）跟在最后。只往末尾长：正在说的那句落进过程、回答落进对话都在原处换下，不挪位置。
/// 一轮里最新的那段话与前面说过的隔开一档（`apart`）：做完的是回答，在跑的是正在说的或刚说完的那句。
/// 隔开的总是最新那段，它落进过程、落成回答时间距不变，读着的那段不跳。
/// 开没开记在对话那一层（`RoundFolds`），按这一轮各项的身份认（`Chat.keys`）：在跑那块与回答那块有共同的项就是同一轮，
/// 收尾时升成回答的那句话从过程里拿走也认得出，在跑时点开的，回答落下后照样开着
struct RoundProcess: View {
    let tools: ChatMessage.Tools?
    var took: String?
    var draft: String?
    var speaking = false
    let session: SessionState
    var message: UUID?
    var fadesIn = true
    @Environment(\.palette) private var palette
    @Environment(\.roundFolds) private var folds
    @State private var flippedHere = false

    private var fold: Binding<Bool> {
        let preset = DebugHooks.args.layoutOpts.toolsOpen, round = Chat.keys(tools)
        guard !round.isEmpty, let folds else { return Binding { preset != flippedHere } set: { flippedHere = $0 != preset } }
        return Binding { preset == folds.flipped.isDisjoint(with: round) } set: { open in
            if open != preset { folds.flipped.formUnion(round) } else { folds.flipped.subtract(round) }
        }
    }

    var body: some View {
        let open = fold.wrappedValue
        let items = tools?.items ?? [], process = Chat.process(tools)
        let parts = Chat.parts(items).filter { if case .steps = $0 { open } else { true } }
        let said = items.indices.filter { items[$0].kind == .said }
        let newest = message == nil && draft == nil && said.count > 1 ? said.last : nil
        if process != nil || !parts.isEmpty || draft != nil {
            VStack(alignment: .leading, spacing: Spacing.item) {
                if let process { summary(process, items: items) }
                ForEach(parts) { part in
                    switch part {
                    case .said(let index):
                        SaidText(text: items[index].target, session: MessageSession(session), reveal: message == nil && index == said.last ? .newest : .landed)
                            .equatable()
                            .padding(.top, index == newest ? Self.apart : 0)
                            .transition(fadesIn ? .entry : .identity)
                    case .steps(let range): NoteThread { list(items[range]) }.transition(.opacity)
                    }
                }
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

    @ViewBuilder private func summary(_ process: Chat.Process, items: [ChatMessage.Tools.Item]) -> some View {
        if let tools, tools.steps > 0 {
            let listed = items.contains { $0.kind != .said }
            Fold(open: fold, toggles: listed) {
                Paced(value: process, live: message == nil) { header($0, open: listed ? fold.wrappedValue : nil) }
                    .accessibilityElement(children: .ignore).accessibilityLabel(Dotted(process.spoken.parts + [took]).spoken)
                    #if os(macOS)
                    .help(process.spoken.visible)
                    #endif
            } content: {
                if !tools.images.isEmpty {
                    NoteThread {
                        ChatImages(hashes: tools.images, alignment: .leading, side: Self.imageSide, perRow: Self.imageRow, rows: fold.wrappedValue ? nil : 1)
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
    private static let imageRow = 4

    private func header(_ process: Chat.Process, open: Bool?) -> some View {
        NoteLine(open: open) {
            Image(.tool).imageScale(.small)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                if let took { Text(took).fixedSize() }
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

    @ViewBuilder private func list(_ items: ArraySlice<ChatMessage.Tools.Item>) -> some View {
        ForEach(Chat.rows(items, settled: message != nil), id: \.self) { row in
            switch row {
            case .step(let index): StepRow(item: items[index], session: session, message: message, index: index)
            case .looks(let range): LooksRow(range: range, items: items, session: session, message: message)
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

/// 在跑时轮头的数字变得比滚一次还快，滚着读不清、每滚一次都要合成一遍：最多每滚完一次（`Motion.Spring.nudge` 落定的时长）换一次，
/// 其间来的变化并进下一次；落定了（`live` 为假）直接跟着值。
private struct Paced<Value: Equatable, Content: View>: View {
    let value: Value
    let live: Bool
    @ViewBuilder let content: (Value) -> Content
    @State private var shown: Value?
    @State private var rolledAt: ContinuousClock.Instant?

    private struct Key: Equatable {
        let value: Value
        let live: Bool
    }

    var body: some View {
        content(live ? shown ?? value : value)
            .task(id: Key(value: value, live: live)) {
                guard live else {
                    shown = nil
                    return
                }
                if let rolledAt, case let wait = rolledAt + .seconds(Motion.Spring.nudge.settlingDuration) - .now, wait > .zero {
                    guard (try? await Task.sleep(for: wait)) != nil else { return }
                }
                shown = value
                rolledAt = .now
            }
    }
}

private struct SaidText: View, Equatable {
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
            HStack(alignment: .firstTextBaseline, spacing: Note.spacing) {
                Image(RoundProcess.icon(counts.max { $0.count < $1.count }?.kind ?? .other))
                    .font(Typography.caption2).foregroundStyle(palette.ink3).readerHidden(true).noteGlyph()
                Text(Dotted(counts.map(\.spoken)).visible).font(Typography.caption).foregroundStyle(palette.ink3).lineLimit(1)
                if failed > 0 { Text("\(failed) 失败").font(Typography.caption).foregroundStyle(palette.failure).fixedSize() }
                DisclosureChevron(open: open)
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
        } content: {
            if open {
                NoteThread {
                    ForEach(Array(range), id: \.self) { index in StepRow(item: items[index], session: session, message: message, index: index) }
                }
            }
        }
    }
}

@MainActor @Observable
final class RoundFolds {
    var flipped: Set<String> = []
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
    var wraps = false
    @ViewBuilder let status: Status
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Note.spacing) {
            Image(icon)
                .font(Typography.caption2).foregroundStyle(palette.ink3)
                .readerHidden(true).noteGlyph()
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
