import CueStore
import SwiftUI

struct CueSegment: View, Equatable {
    let rows: [CueRow]

    @Environment(AppServices.self) private var services

    nonisolated static func == (a: Self, b: Self) -> Bool { a.rows.map(\.key) == b.rows.map(\.key) }

    /// 新到的淡入由 `ChatRows` 挂在插进来的那一格上（`equatable()` 外面）：挂在格子里面的过渡不会播。各格用 `equatable()` 包着，带时间的一格也只是一个子视图（`ChatRows` 按一格一个认，`CueRow` 的时间与内容在它自己的竖排里）。
    var body: some View {
        ChatRows(rows, id: \.row.id, spacing: 0, enters: { CueRow.enters($0.row, swapsInPlace: services.cueOnDutyHere) }) { row in
            row.equatable().benchSpot(row.row.id)
        }
    }
}

struct CueRow: View, Equatable {
    let row: CueThread.Row
    let shots: [CueShown]
    let joined: Bool
    let stamp: Date?
    let unread: Bool
    let settled: Bool
    let bar: BarReveal?
    let acts: Acts
    @Binding var opened: PreviewOpening?
    @Binding var seen: [UUID: Date]
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.chatMargin) private var margin

    nonisolated struct Key: Equatable {
        let row: CueThread.Row, shots: [CueShown], joined: Bool, stamp: Date?, unread: Bool, settled: Bool, bar: BarReveal?, acts: Acts
    }

    nonisolated var key: Key {
        Key(row: row, shots: shots, joined: joined, stamp: stamp, unread: unread, settled: settled, bar: bar, acts: acts)
    }

    nonisolated static func == (a: Self, b: Self) -> Bool { a.key == b.key }

    /// 时间与内容排进同一个竖排：并列的两个视图在外面的修饰（`equatable()`、`benchSpot`、过渡）下会被叠到同一处。
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let stamp, !railed { SkyStamp(date: stamp).onSky().padding(.top, CuePage.stampAbove) }
            item
        }
        .layoutValue(key: ChatSaid.self, value: row.speaker == .leading ? 0 : nil)
    }

    /// 动静与经过挂在轨上，时间是它们那条轨的头一个节点（各自画，同下面的接上）；气泡前面的时间单独一行。
    private var railed: Bool {
        switch row {
        case .notes, .process: true
        case .you, .cue, .result: false
        }
    }

    private var item: some View {
        content
            .environment(\.cueFresh, unread)
            .padding(.top, stamp == nil ? CuePage.gap(before: row.speaker, joined: joined) : railed ? CuePage.stampAbove : CuePage.stampBelow)
            .background(alignment: .bottom) {
                if unread {
                    CueEndProbe { visible in seen[row.id] = visible ? row.date : nil }
                }
            }
    }

    /// 在干活的那只这时正从它的位置上让开（`LiveFigure`）：说话时它一缩一跳走掉，气泡接着就露；多一行经过时它先往下走，那一行再在让出来的地方显出来。
    static func enters(_ row: CueThread.Row, swapsInPlace: Bool) -> AnyTransition {
        if case .process = row { return .opacity.animation(Motion.fade.delay(0.2)) }
        return arrives(row, swapsInPlace: swapsInPlace) ? .opacity.animation(Motion.fade.delay(0.1)) : .identity
    }

    static func arrives(_ row: CueThread.Row, swapsInPlace: Bool) -> Bool {
        switch row {
        case .cue: !swapsInPlace
        case .result: true
        default: false
        }
    }

    @ViewBuilder private var content: some View {
        let cue = workspace.cue
        switch row {
        case .you(let message):
            let said = Said.cue(message, host: cue.hostID), box = Bindable(cue).draft
            SpeechBubble(
                id: message.id, text: message.text,
                underway: said.stage(at: services.speech, cueBusySince: cue.busySince).map { SpeechBubble.Underway(said: said, stage: $0, box: box) },
                look: .cue(joined: joined), acts: acts, actions: MessageActions(text: message.text, kind: .cue))
        case .cue(let message, let task):
            CueSays(message: message, task: task, shots: shots, open: { opened = $0 }, joined: joined, bar: bar, reveal: settled ? .landed : .newest)
        case .result(let message, let task):
            CueSays(message: message, task: task, shots: shots, open: { opened = $0 }, card: true, bar: bar)
        case .notes(let notes):
            CueNoteLog(notes: notes, settled: settled && !unread, stamp: stamp).padding(.trailing, besideSteps)
        case .process(_, let touches):
            CueTrace(touches: touches, stamp: stamp).frame(maxWidth: .infinity, alignment: .leading).onSky().padding(.trailing, besideSteps)
        }
    }

    /// 靠右的时间让开右下角那两步（`ChatSteps`），对话两侧留的边已经占去的那截不再让
    private var besideSteps: CGFloat { max(0, Spacing.replySide + FloatingGlyph.face + FloatingGlyph.margin - margin) }
}

struct CueEnding: View {
    let thread: CueThread
    let presence: CuePresence
    let newestSaid: Date?
    let joined: Bool
    let taken: CGFloat
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    var body: some View {
        #if os(macOS)
        let draft = services.cue.keeper?.speech.draft, said = draft.flatMap { $0.mark.landed(newestReply: newestSaid, record: nil) ? nil : $0 }
        #endif
        VStack(alignment: .leading, spacing: 0) {
            #if os(macOS)
            if let said {
                BubbleWidth(fraction: CueBubble.cueWidth, edge: .leading) {
                    MarkdownText(source: said.text, reveal: services.cue.keeper?.speech.speaking == true ? .speaking : .landed).equatable().cueBubble(joined: joined)
                }
                .padding(.top, CuePage.gap(before: .leading, joined: joined))
                .transition(.asymmetric(insertion: .arrival, removal: .identity))
            }
            ChatLiveSlot(gap: CuePage.gap(before: nil, joined: false), font: Typography.secondary, floating: 0, taken: taken) { figure(speaking: draft != nil) }
            #else
            ChatLiveSlot(gap: CuePage.gap(before: nil, joined: false), font: Typography.secondary, floating: 0, taken: taken) { figure(speaking: false) }
            #endif
        }
        #if os(macOS)
        .layoutValue(key: ChatSpeaking.self, value: said != nil)
        #endif
    }

    /// 手里已经有你的话了，它就是为那句忙的，还挂着的是后来的
    private var cause: FigureCause {
        let cue = workspace.cue
        let hanging = !thread.inHand && thread.drops.contains { Said.cue($0, host: cue.hostID).stage(at: services.speech, cueBusySince: cue.busySince) == .underway }
        return FigureCause(hanging: hanging, read: thread.read)
    }

    private func figure(speaking: Bool) -> some View {
        LiveFigure(live: speaking ? nil : FigureLive(cue: presence, now: workspace.cue.now), handoff: FigureHandoff(reply: newestSaid, speaking: speaking), cause: cause, onSky: true, drawn: workspace.cue.face == .talk) { workspace.cue.working = $0 }
    }
}
