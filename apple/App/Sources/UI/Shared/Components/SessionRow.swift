import CueStore
import SwiftUI

struct SessionRow: View {
    let session: SessionState
    let project: Project?
    let talk: SessionTalk?
    var end: Speech.Trip?
    var rename: DeliveryRequest?
    var task: SessionTask?
    let undelivered: Int
    var style = Style.compact
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.searchHighlight) private var highlight

    struct Style {
        var name: Font
        var line: Font
        var meta: Font
        var mark: CGFloat
        var spacing: CGFloat
        var card = false

        static let page = Style(name: Typography.bodyStrong, line: Typography.secondary, meta: Typography.meta, mark: 18, spacing: Spacing.tight, card: true)
        static let compact = Style(name: Typography.body, line: Typography.meta, meta: Typography.meta, mark: 13, spacing: 1)
    }

    var body: some View {
        let shown = workspace.shown(session, talk: talk)
        let facts = workspace.facts(session, shown: shown, end: end, rename: rename, at: services.speech)
        Group {
            if style.card {
                card(shown: shown, facts: facts)
            } else {
                compact(shown: shown, facts: facts)
            }
        }
        .relayArrival(session: session.sessionID)
    }

    private var ended: Bool { session.staysEnded(by: talk?.latest, at: services.speech) }

    private func card(shown: SessionShown, facts: RowFacts) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
            if !ended { AgentGrain(agent: session.agent, shown: shown, side: style.mark, announces: shown.isQuiet).relaySpot(session: session.sessionID) }
            VStack(alignment: .leading, spacing: style.spacing) {
                headline(shown: shown)
                MetaLine(spacing: Spacing.item, gap: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                        if let searchHit {
                            Text(Highlight.matches(searchHit, highlight)).foregroundStyle(palette.ink2)
                        } else if ended {
                            recap.foregroundStyle(palette.ink3)
                        } else {
                            if !shown.isQuiet { StateWord(shown: shown).fixedSize() }
                            if let note = facts.note {
                                NoteWord(note: note)
                            } else if let handoff = workspace.handoff(of: session, shown: shown) {
                                HandoffLine(handoff: handoff).foregroundStyle(palette.ink2)
                            } else if let progress = progress(shown) {
                                Text(progress).foregroundStyle(palette.ink2)
                            }
                        }
                    }
                } meta: {
                    if let context = facts.context { ContextFact(meter: context).font(style.meta) }
                }
                .font(style.line)
                .lineLimit(1)
            }
        }
        .contentTransition(.opacity)
        .animation(Motion.fade, value: shown)
        .animation(Motion.fade, value: facts)
        .sessionCard(wash: ended ? nil : shown.wash(palette))
        .accessibilityElement(children: .combine)
    }

    private var recap: Text {
        if let reply = SessionProgress.line(of: session) { return Text(reply) }
        if let folder = session.folder { return Text("\(Image(.folder)) \(folder)").accessibilityLabel("在 \(folder)") }
        return Text(verbatim: " ")
    }

    private func compact(shown: SessionShown, facts: RowFacts) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
            AgentGrain(agent: session.agent, shown: shown, side: style.mark, announces: shown.isQuiet).relaySpot(session: session.sessionID)
            VStack(alignment: .leading, spacing: style.spacing) {
                headline(shown: shown)
                MetaLine(alignment: .center, spacing: Spacing.item, gap: 0) {
                    if let searchHit {
                        Text(Highlight.matches(searchHit, highlight)).foregroundStyle(palette.ink2).lineLimit(1)
                    } else {
                        StatusLine(shown: shown, facts: facts, handoff: workspace.handoff(of: session, shown: shown), ask: ask(shown))
                    }
                } meta: {
                    if let context = facts.context { ContextFact(meter: context) }
                }
                .font(style.line)
            }
            .contentTransition(.opacity)
            .animation(Motion.fade, value: shown)
            .animation(Motion.fade, value: facts)
        }
        .accessibilityElement(children: .combine)
    }

    private func ask(_ shown: SessionShown) -> String? { shown.waitsForYou ? session.awaited?.line : nil }

    /// 你的话还在路上时不写：手上那段回答说的是你回它之前的事。
    private func progress(_ shown: SessionShown) -> String? {
        if case .delivery = shown.status, shown.undelivered == nil { return nil }
        return ask(shown) ?? SessionProgress.note(of: session, failure: nil)
    }

    private var name: TaskName { TaskName(task, session: session.title(renamedBy: rename, at: services.speech)).or(place: session.place(in: project)) }

    private func headline(shown: SessionShown) -> some View {
        let name = name
        return MetaLine(spacing: Spacing.item, gap: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.glyph) {
                Text(name: Text(Highlight.matches(name.title, highlight)), step: name.step, font: style.meta, ink: palette.ink3)
                    .font(style.name).emphasis(shown.isNewReply ? .bold : nil)
                    .foregroundStyle(style.card && ended ? palette.ink2 : palette.ink).lineLimit(1)
                if ended, style.card { AgentMark(session: session, font: style.meta, named: false).fixedSize() }
            }
        } meta: {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.glyph) {
                if shown.undelivered == nil, let unsent = Chat.undeliveredNote(undelivered) {
                    UndeliveredMark().font(style.meta).emphasis(.bold).iconLabel(unsent)
                }
                if style.card, let project { ProjectGlyph(project: project, size: Self.placeIcon).iconLabel("在 \(project.shownName)") }
                if shown.waitsForYou { MacOffMark(session: session) }
                SessionElapsed(shown: shown, font: style.meta, style: .span)
            }
        }
    }

    private static let placeIcon: CGFloat = 12

    private var searchHit: String? {
        let terms = highlight.split(whereSeparator: \.isWhitespace)
        let hits = { (text: String?) in text.map { text in terms.contains { text.localizedCaseInsensitiveContains($0) } } ?? false }
        guard !terms.isEmpty, !hits(name.title), !hits(project?.shownName ?? session.folder),
              let prompt = (session.pendingPrompt ?? session.lastPrompt)?.split(whereSeparator: \.isWhitespace).joined(separator: " "),
              let hit = terms.lazy.compactMap({ prompt.range(of: $0, options: .caseInsensitive) }).first else { return nil }
        let start = prompt.index(hit.lowerBound, offsetBy: -Self.leadIn, limitedBy: prompt.startIndex) ?? prompt.startIndex
        return String(localized: "你说：\(start == prompt.startIndex ? "" : "…")\(String(prompt[start...]))")
    }

    private static let leadIn = 6
}

extension SessionRow: Equatable {
    static func == (a: Self, b: Self) -> Bool {
        a.session == b.session && a.project == b.project && a.talk == b.talk && a.end == b.end && a.rename == b.rename && a.task == b.task
            && a.undelivered == b.undelivered && a.style.card == b.style.card && a.style.mark == b.style.mark
    }
}

struct SessionCard: ViewModifier {
    var wash: Color?
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card)
        content
            .padding(.horizontal, Spacing.inset).padding(.vertical, Spacing.group)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                shape.fill(wash ?? palette.paper)
                    .animation(Motion.fade, value: wash)
            }
    }
}

extension View {
    func sessionCard(wash: Color? = nil) -> some View { modifier(SessionCard(wash: wash)) }
}

private struct StateWord: View {
    let shown: SessionShown
    @Environment(\.palette) private var palette

    var body: some View {
        Text(shown.label).emphasis(.bold).foregroundStyle(shown.labelTint(palette))
    }
}

private struct NoteWord: View {
    let note: RowFacts.Note
    @Environment(\.palette) private var palette

    var body: some View { Text(note.text).foregroundStyle(note.isFailure ? palette.failure : palette.ink2) }
}

private struct StatusLine: View {
    let shown: SessionShown
    let facts: RowFacts
    let handoff: CueHandoff?
    let ask: String?
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: Spacing.item) {
            facts(of: shown).layoutPriority(1)
            if facts.note == nil, handoff == nil, let ask { FlooredWidth { Text(ask).foregroundStyle(palette.ink2) } }
        }
        .lineLimit(1)
    }

    private func facts(of shown: SessionShown) -> some View {
        FactsLayout {
            if !shown.isQuiet { StateWord(shown: shown).fact() }
            if let note = facts.note { NoteWord(note: note).fact() }
            if let handoff { HandoffLine(handoff: handoff).foregroundStyle(palette.ink2).fact() }
            if let subagents = facts.subagents { SubagentCount(summary: subagents).fact() }
        }
    }
}

/// 一行里的上下文读数：圆弧加百分数（同输入框旁的 `ContextGauge`），宽不过一个"19 分钟"；"上下文"这几个字只在悬停提示与读屏里。
/// 圆弧跟着这一行的字号。
struct ContextFact: View {
    let meter: ContextMeter
    @Environment(\.palette) private var palette
    @Environment(\.font) private var font
    @Environment(\.fontResolutionContext) private var fonts

    var body: some View {
        HStack(spacing: Spacing.hair) {
            ContextArc(meter: meter, side: (font ?? .body).resolve(in: fonts).pointSize)
            Text(verbatim: meter.percent).foregroundStyle(meter.level == .critical ? palette.failure : palette.ink).emphasis(.bold).counting(meter.used)
        }
        .help(meter.help.visible)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(meter.help.spoken)
    }
}

/// 每次排版各量一次理想宽度，不像 `ViewThatFits` 那样把每种排法都试排一遍。
private struct FactsLayout: Layout {
    var spacing = Spacing.item

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let full = sizes.map(\.width).reduce(0, +) + spacing * CGFloat(max(sizes.count - 1, 0))
        return CGSize(width: min(proposal.width ?? full, full), height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, fits = true
        for (index, subview) in subviews.enumerated() {
            let ideal = subview.sizeThatFits(.unspecified)
            let room = bounds.maxX - x
            let width = !fits ? 0 : ideal.width <= room + 0.5 ? ideal.width : index == 0 ? max(room, 0) : 0
            if index > 0, width == 0 { fits = false }
            subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: width, height: ideal.height))
            if width > 0 { x += width + spacing }
        }
    }
}

extension View {
    func fact() -> some View { frame(minWidth: 0, alignment: .leading).clipped() }
}
