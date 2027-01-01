import CueStore
import CueText
import SwiftUI

extension AnyTransition {
    static let entry = AnyTransition.opacity.animation(Motion.fade)

    /// 对话末尾新到的一颗（气泡、提示）淡入。贴着最新时滚动区先把上面的对话撑上去、让出它的位置（`ContentLift.slide`，渲染端平移），让开了它再在终位淡入：
    /// 让的途中它在终位下方——压着留在原处的角色，Cue 页上还在回复框的玻璃后面（那时露出来会被折射成怪字）。不缩放：有字的一块缩放时每帧重画字形（`Bubble.swift`）。
    /// 哪几种用它只写在 `ChatEntry.arrivesLate`、`CueRow.arrives`：各条（`ChatRows`）与新起的一段（`ChatSegments`）都按那里。
    static let arrival = AnyTransition.opacity.animation(Motion.fade.delay(Motion.Glide.duration))
}

enum BubbleLook: Hashable {
    case session
    case cue(joined: Bool)

    var shape: UnevenRoundedRectangle {
        switch self {
        case .session: UnevenRoundedRectangle(cornerRadii: .init(topLeading: Radius.sheet, bottomLeading: Radius.sheet, bottomTrailing: Radius.sheet, topTrailing: Radius.sheet))
        case .cue(let joined): CueBubble.shape(.trailing, joined: joined)
        }
    }

    var padding: EdgeInsets {
        switch self {
        case .session: EdgeInsets(top: Spacing.group, leading: Spacing.block, bottom: Spacing.group, trailing: Spacing.block)
        case .cue: CueBubble.padding
        }
    }

    var statusSpacing: CGFloat { self == .session ? 6 : 2 }
}

struct UserBubble: View {
    static let foldedLines = 6
    static let widthFraction: CGFloat = 0.78

    let id: UUID
    let stored: String
    let look: BubbleLook
    /// 还没读到、还在对话里的那几句；读到了就没有
    var stage: SpeechStage?
    var fromCue = false
    var caller: ChatCaller?
    var quote: BubbleQuote?
    var menu: MessageActions?

    var body: some View {
        let face = UserBubbleFace(id: id, stored: stored, look: look, stage: stage, fromCue: fromCue, caller: caller, quote: quote)
        BubbleWidth(fraction: Self.widthFraction, edge: .trailing, aside: SpeechMark.room(stage)) {
            Group { if stage == nil { face.landsHere(id, face: face) } else { face } }
                #if os(iOS)
                .contentShape(.contextMenuPreview, look.shape)
                #endif
                .contextMenu { menu }
        }
    }
}

/// 气泡本身：对话里的，与正从水滴落进对话的（`LandingLayer`）同一份
struct UserBubbleFace: View {
    let id: UUID
    let stored: String
    let look: BubbleLook
    var stage: SpeechStage?
    var fromCue = false
    var caller: ChatCaller?
    var quote: BubbleQuote?
    @Environment(\.chatFolds) private var folds

    var body: some View {
        let parts = BubbleParts(stored), text = parts.text, images = parts.images, skill = SkillCall.parse(text)
        VStack(alignment: .trailing, spacing: Spacing.tight) {
            if !text.isEmpty || images.isEmpty {
                BubbleText(
                    id: id, text: skill?.line ?? text, look: look, stage: stage, fromCue: fromCue, caller: caller, foldedLines: UserBubble.foldedLines,
                    quote: quote, fold: folds!.bubbles[id] ?? ChatFolds.Bubble())
            }
            if let skill, !skill.body.isEmpty { SkillBody(id: id, skill: skill) }
            if !images.isEmpty { ChatImages(hashes: images).opacity(stage.opacity) }
            if !parts.files.isEmpty { ChatFiles(files: parts.files).opacity(stage.opacity) }
        }
    }
}

private extension SpeechStage? {
    var opacity: Double { self == nil || self?.failed == true || self?.waits == true ? 1 : 0.7 }
}

/// 气泡怎么够到它的操作：长按或右键的菜单，或下面的一排
nonisolated enum Acts {
    case menu, bar

    #if os(macOS)
    static let platform = bar
    #else
    static let platform = menu
    #endif
}

nonisolated struct BubbleParts {
    let text: String
    let images: [String]
    let files: [DraftFile]

    init(_ stored: String) {
        guard CueFormat.hasAttachments(stored) else {
            (text, images, files) = (CueFormat.plainText(stored), [], [])
            return
        }
        let tokens = CueFormat.parse(stored)
        text = CueFormat.plainText(tokens.map { if case .text(let text) = $0 { text } else { "" } }.joined())
        var seen = Set<DraftFile>()
        let attached = tokens.compactMap(DraftFile.init).filter { seen.insert($0).inserted }
        images = attached.filter(\.isPictured).map(\.key)
        files = attached.filter { !$0.isPictured }
    }
}

private struct SkillBody: View {
    let id: UUID
    let skill: SkillCall
    @Environment(\.palette) private var palette
    @Environment(\.chatFolds) private var folds

    var body: some View {
        let open = folds!.open([id.uuidString], preset: false)
        Fold(open: open) {
            NoteLine(icon: .readFile, open: open.wrappedValue) { Text("技能 \(skill.name) 的正文").foregroundStyle(palette.ink3) }
        } content: {
            if open.wrappedValue { NoteThread { MarkdownText(source: skill.body).equatable() }.frame(maxWidth: .infinity, alignment: .leading) }
        }
    }
}

struct BubbleText: View {
    let id: UUID
    let text: String
    let look: BubbleLook
    var stage: SpeechStage?
    var fromCue = false
    var caller: ChatCaller?
    var foldedLines: Int?
    var quote: BubbleQuote?
    /// 从对话那一层记着的起，改了再记回去
    @State var fold: ChatFolds.Bubble
    @Environment(\.palette) private var palette
    @Environment(\.chatFolds) private var folds

    var body: some View {
        let shape = look.shape
        HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
            if fromCue { CueMark().alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 } }
            VStack(alignment: .leading, spacing: Spacing.tight) {
                if let caller { CallerLine(caller: caller) }
                if let quote { QuoteLine(quote: quote) }
                if fold.truncated {
                    RisingFold(open: $fold.open, alignment: .trailing) {
                        DisclosureChevron(open: fold.open)
                            .frame(width: Self.toggle, height: Self.toggle).pressFace(.circle)
                            .frame(maxWidth: Self.toggleWidth, alignment: .trailing).contentShape(.interaction, .rect)
                            .padding(.trailing, -Spacing.item).padding(.top, -Spacing.tight).padding(.bottom, -Spacing.item)
                            .accessibilityLabel(fold.open ? Text("收起") : Text("展开"))
                    } content: { unfolded in
                        words(unfolded: unfolded)
                    }
                } else {
                    words(unfolded: false)
                }
            }
        }
            .padding(look.padding)
            .background(fromCue ? .clear : palette.bubble, in: shape)
            .overlay { BubbleEdge(id: id, shape: shape, failed: stage?.failed == true, fromCue: fromCue) }
            // 只补间深浅。整块挂 `animation(_:value:)` 的话连位置也补间：落进对话那一下上面的正好变了高，气泡就从旧位置滑过来
            .animation(Motion.fade) { $0.opacity(stage.opacity) }
            .onChange(of: fold) { folds!.bubbles[id] = fold }
    }

    private func words(unfolded: Bool) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: SpeechMark.gap) {
            Paragraphs(mentioned, lineSpacing: Typography.readingLineSpacing, lineLimit: unfolded ? nil : foldedLines)
                .font(Typography.reading).foregroundStyle(palette.ink)
                .background(alignment: .topLeading) { if let foldedLines, !unfolded { truncationProbe(lineLimit: foldedLines) } }
                .fadesEdge(.bottom, when: fold.truncated && !fold.open)
            SpeechMark(stage: stage)
        }
    }

    /// 点名的几处（`@Codex`）加重
    private var mentioned: AttributedString {
        var shown = AttributedString(text)
        for mention in AgentMention.all(in: text) {
            guard let range = Range(mention.range, in: shown) else { continue }
            shown[range].inlinePresentationIntent = .stronglyEmphasized
        }
        return shown
    }

    private static let toggle: CGFloat = 24
    #if os(macOS)
    private static let toggleWidth: CGFloat? = nil
    #else
    private static let toggleWidth: CGFloat? = .infinity
    #endif

    private func truncationProbe(lineLimit: Int) -> some View {
        GeometryReader { shown in
            let folded = shown.size.height
            Paragraphs(verbatim: text, lineSpacing: Typography.readingLineSpacing, lineLimit: lineLimit + 1).font(Typography.reading).fixedSize(horizontal: false, vertical: true)
                .frame(width: shown.size.width, alignment: .leading)
                .hidden()
                .onGeometryChange(for: Bool.self) { $0.size.height > folded + 1 } action: { fold.truncated = $0 }
        }
    }
}

private struct BubbleEdge: View {
    let id: UUID
    let shape: UnevenRoundedRectangle
    let failed: Bool
    let fromCue: Bool
    @Environment(\.palette) private var palette
    @Environment(\.chatHighlight) private var highlight

    var body: some View {
        if failed {
            shape.strokeBorder(palette.failure).transition(.entry)
        } else {
            ZStack {
                if let edge = fromCue ? palette.track : palette.bubbleEdge { shape.strokeBorder(edge) }
                if let lit = highlight[id] { shape.strokeBorder(palette.signature, lineWidth: 2).lights(lit) }
            }
            .transition(.entry)
        }
    }
}

struct AnswerBubble: View {
    let id: UUID
    let answer: String
    let quote: BubbleQuote?
    let look: BubbleLook
    var actions: MessageActions?

    var body: some View {
        UserBubble(id: id, stored: answer, look: look, quote: quote, menu: Acts.platform == .menu ? actions : nil)
            #if os(macOS)
            .gapBar(actions)
            #endif
    }
}

nonisolated struct BubbleQuote: Equatable, Sendable {
    let text: String
    var target: UUID?
}

/// 叫它来帮忙的那条会话说的（`cuepad call`）：是哪一条，点过去看。
private struct CallerLine: View {
    let caller: ChatCaller
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        Button { workspace.openSession(SessionState.recordID(sessionID: caller.session), sessionID: caller.session) } label: {
            Label { Text("来自「\(caller.name)」").lineLimit(1) } icon: { Image(.session).imageScale(.small) }
                .font(Typography.secondary).foregroundStyle(palette.ink2)
        }
        .buttonStyle(PressStyle())
        .accessibilityHint("打开会话")
    }
}

private struct QuoteLine: View {
    let quote: BubbleQuote
    @Environment(\.chatJump) private var jump
    @Environment(\.palette) private var palette

    var body: some View {
        let line = Label { Text(quote.text).lineLimit(2).multilineTextAlignment(.leading) } icon: { Image(.yourAnswer).imageScale(.small) }
            .font(Typography.secondary).foregroundStyle(palette.ink2)
            .accessibilityLabel("回答：\(quote.text)")
        if let target = quote.target, let jump {
            Button { jump(target) } label: { line }.buttonStyle(PressStyle()).accessibilityHint("回到该问题")
        } else {
            line
        }
    }
}
