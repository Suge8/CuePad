import CueStore
import SwiftUI

struct CuePage: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @State private var thread: CueThread?
    @State private var follow = ChatFollow()
    @State private var opened: PreviewOpening?
    @State private var seen: [UUID: Date] = [:]

    static let readingWidth = Spacing.reading
    static let inset = Spacing.page

    private var cue: CueWatch { workspace.cue }
    private var catchingUp: Bool { services.syncing.isCatchingUp(on: cue.hostID) }
    var body: some View {
        page
            .backgroundPreferenceValue(CueStandKey.self) { CueSky(cue: cue, stand: $0) }
            .environment(\.skyPage, true)
            .observing(services.store, into: $thread, onError: workspace.fail) { try CueThread.read(from: $0) }
            .previewPresenter($opened, reply: .cue)
            .panel(isPresented: Bindable(cue).showsSchedules) { CueSchedulePage() }
            .modifier(CueViewing(thread: thread, catchingUp: catchingUp, seen: $seen, follow: $follow))
            .onChange(of: thread?.rows.isEmpty == true, initial: true) { cue.untalked = $1 }
            .onChange(of: thread != nil, initial: true) { _, loaded in
                guard loaded else { return }
                DebugHooks.mark("cue")
            }
    }

    #if os(macOS)
    private var page: some View {
        FloatingReply {
            chat.frame(maxWidth: .infinity, maxHeight: .infinity)
        } reply: {
            bottom()
        }
        .underGlass()
    }
    #else
    private var page: some View {
        FloatingReply(resigns: { cue.editing == nil }) {
            chat
        } reply: {
            bottom()
        }
        .scrollDismissesKeyboard(.interactively)
        .floatingHeader(.verbatim(cue.name), height: CueHeader.height) { CueHeader() }
    }
    #endif

    /// 读不出来时也排一个真的视图：读库的订阅挂在页上，等视图出现才启动。
    private var chat: some View {
        ZStack {
            Group { faces }.modifier(Behind(cue: cue))
            CueMemoryFace(below: Beyond(cue: cue, side: .memory), said: thread?.messages.last { $0.author == .known(.cue) })
        }
    }

    @ViewBuilder private var faces: some View {
        Group {
            if let thread, !thread.rows.isEmpty {
                CueFaces {
                    CueHold(notes: thread.newestNotes, above: Beyond(cue: cue, side: .hold))
                } talk: {
                    CueTalk(thread: thread, presence: cue.presence.caughtUp(owed: thread.owed), catchingUp: catchingUp, follow: $follow, opened: $opened, seen: $seen)
                }
                .transition(.identity)
            } else if thread != nil {
                CueWelcomeChat().transition(.asymmetric(insertion: .identity, removal: .opacity))
            } else {
                Color.clear
            }
        }
        // 说出第一句时它带你的那几句与右边那几下淡出，不在一帧里换成对话；对话照它自己的出场（发出的那句从输入框飞进来）
        .animation(Motion.fade, value: thread?.rows.isEmpty)
    }

    private func bottom() -> some View {
        VStack(spacing: 0) {
            if let thread, !thread.rows.isEmpty, !cue.canHear {
                CueWelcome(intro: false).fixedSize(horizontal: false, vertical: true).padding(.bottom, Spacing.item).transition(.opacity)
            }
            #if os(macOS)
            CueVoicePanel()
            #endif
            DropTray(drops: drops, box: Bindable(cue).draft, look: .cue(joined: false)) {
                if !calling, !writing, cue.canHear || workspace.layout == .narrow {
                    CueComposer(style: .page, takesFocusRequests: true, sent: { follow.sent() })
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .animation(Motion.fade, value: cue.canHear)
        .animation(Motion.fade, value: calling)
        .animation(Motion.fade, value: writing)
    }

    private var drops: [SpokenDrop] {
        guard let thread else { return [] }
        let stored = thread.drops.compactMap { SpokenDrop(.cue($0, host: cue.hostID), at: services.speech, cueBusySince: cue.busySince) }
        return workspace.launching.drops(stored, to: .cue, besides: thread.mine)
    }

    /// 触屏上正改着一条记忆：键盘已经占去半屏，回复框让开，剩下的都给那张纸。
    private var writing: Bool {
        #if os(iOS)
        cue.editing != nil
        #else
        false
        #endif
    }

    private var calling: Bool {
        #if os(macOS)
        workspace.voiceViewState.presentation().activeHere
        #else
        false
        #endif
    }
}

/// 对话那一面。只收它要画的：近况换了说法、水滴来去都重画整页，它收到的没变就不重排。
private struct CueTalk: View {
    let thread: CueThread
    let presence: CuePresence
    let catchingUp: Bool
    @Binding var follow: ChatFollow
    @Binding var opened: PreviewOpening?
    @Binding var seen: [UUID: Date]
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @State private var reveals = RevealLedger()

    /// 停在最新处时右下角可能叠着两步（`ChatSteps`）：宽屏的右栏里，字排到它跟前，末尾给上面那一步让出一格。手机上字在它左边就排完了。
    private var stepsInset: CGFloat { workspace.layout == .wide ? FloatingGlyph.face : 0 }

    var body: some View {
        let rows = thread.rows
        ChatColumn(
            followKey: FollowKey(thread, live: presence.shown != nil), readingWidth: CuePage.readingWidth, inset: CuePage.inset, follow: $follow,
            place: .cue, mine: thread.mine, ids: rows.map(\.id), paging: CuePage.paging(thread),
            holding: catchingUp, start: workspace.launching.contains(.cue) ? nil : rows.first { thread.unread.contains($0.id) }?.id, below: Beyond(cue: workspace.cue, side: .talk)
        ) { window in
            let last = rows.last?.id, resting = presence.shown == nil
            let newest = thread.messages.last { $0.author == .known(.cue) }
            ChatStack(spacing: 0) {
                ChatSegments(items: rows, window: window, size: CuePage.segment, spare: CuePage.spare, arrives: { CueRow.arrives($0, swapsInPlace: services.cueOnDutyHere) ? .arrival : nil }) { items in
                    CueSegment(rows: items.map { item in
                        CueRow(
                            row: item, shots: thread.shots[item.id] ?? [],
                            joined: thread.joined.contains(item.id),
                            stamp: thread.stamps[item.id],
                            unread: thread.unread.contains(item.id), settled: item.id != last,
                            bar: thread.rounds.bar(under: item.id, resting: resting, last: last),
                            acts: thread.joinedBelow.contains(item.id) ? .menu : .platform, opened: $opened, seen: $seen)
                    })
                    .equatable()
                }
                CueEnding(thread: thread, presence: presence, newestSaid: newest?.writtenAt, joined: rows.last?.speaker == .leading,
                    taken: thread.rounds.latest != nil && thread.rounds.latest == last ? MessageBar.taken : 0)
                    .padding(.bottom, stepsInset)
            }
            .reveals(reveals, newest: newest?.id)
            #if os(iOS)
            .environment(\.inlineTextSelection, false)
            #endif
        }
    }

    private struct FollowKey: Equatable {
        var count: Int
        var last: Date?
        var live: Bool

        init(_ thread: CueThread, live: Bool) {
            count = thread.messages.count
            last = thread.messages.last?.modifiedAt
            self.live = live
        }
    }
}

/// side 那面滚到头，外面是另一面。两条路去：点钮一步到，拉着走到哪露到哪；松手接着手上的速度落到一头，这之前他点了钮、离开了这一页的，已经落好了。
/// 记的是哪一面，不是两个闭包：闭包之间比不出一样，拿着它的那面每次都要跟着重排。
struct Beyond {
    let cue: CueWatch
    let side: CueFace

    func go() { cue.turn(to: cue.beyond(side)) }

    func pulled(_ stroke: PullPast.Stroke) {
        switch stroke {
        case .moved(let part): cue.pull(part, from: side)
        case .released(let part, let speed):
            guard let pulled = cue.pulled else { return }
            let part = min(part, 1), crosses = Motion.lands(part, speed: speed), left = (crosses ? 1 : 0) - part
            withAnimation(Motion.travel(velocity: left == 0 ? 0 : speed / left) ?? Motion.fade) { cue.turn(to: crosses ? pulled.to : side) }
        }
    }
}

/// 两面叠着、都挂着，换面只换露哪一面。藏着的那面照样排好新来的（攒到换面那一下，要一次排完、还带着各条的进场），但不算在前台（`pageActive`）：
/// 循环动效、出字、键盘的一步都停。没露过的那面同别的藏着的页一起预先挂上（`Prewarm`）。
/// 换面时重算的只有这里：读 `face` 的写在页上的话，整段对话跟着重算一遍。
private struct CueFaces<Hold: View, Talk: View>: View {
    @ViewBuilder let hold: Hold
    @ViewBuilder let talk: Talk
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let cue = workspace.cue
        ZStack {
            if cue.face == .hold || workspace.prewarmed { side(hold, .hold) }
            if cue.face == .talk || workspace.prewarmed { side(talk, .talk) }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: cue.face) { _, _ in cue.visiting }
    }

    /// 藏着的那面不另关点按（`allowsHitTesting`）：那要逐颗钮通知一遍。露着的铺满整块、摆在上层，点不到下面的。
    private func side(_ content: some View, _ face: CueFace) -> some View {
        let cue = workspace.cue
        return content.pageActive { cue.face == face }.modifier(CueSide(cue: cue, face: face)).zIndex(cue.face == face ? 1 : 0)
    }
}

/// 它记得的那张纸，盖在上面几样之上：还没有对话时也举得起来。怎么展开、收回在它自己那里（`Unrolled`）。
private struct CueMemoryFace: View {
    let below: Beyond
    let said: CueMessage?
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let cue = workspace.cue
        if cue.face == .memory || workspace.prewarmed {
            CueMemorySheet(below: below, said: said)
                .pageActive { cue.face == .memory }.readerHidden(cue.face != .memory)
                // 一直在最上面：收回的路上还盖着来的那面。里面没几颗钮，不像对话那面，关点按不贵
                .allowsHitTesting(cue.face == .memory)
        }
    }
}

/// 举着记忆时让开。对话与举着的那几件各自会让（`CueSide`），还没有对话时它带你的那几句、绕着 Cue 的那一圈（`CueSky`）靠这里。
struct Behind: ViewModifier {
    let cue: CueWatch

    func body(content: Content) -> some View { content.turnFade(1 - cue.shown(.memory)).turning(with: cue) }
}

/// 对话在上，举着的在下：对话从上面下来，举着的往下让（反过来一样）。走一小截、连淡带挪，不整屏滑过去：底下是同一片天。
/// 拉着时每一下重算的只有这一层，不带上里面的对话。
private struct CueSide: ViewModifier {
    let cue: CueWatch
    let face: CueFace

    private static let away: CGFloat = 120

    func body(content: Content) -> some View {
        let shown = cue.shown(face), away = face == .talk ? -Self.away : Self.away
        content
            .modifier(DrawnAt(y: Motion.reduced ? 0 : away * (1 - shown)).ignoredByLayout())
            .turnFade(shown)
            .turning(with: cue)
            .readerHidden(cue.face != face)
    }
}

extension CueWatch {
    /// 换面走的那条，两面与页头同一条。不在看时备着下一次来看的那面（`face`），当场换好
    var turning: Animation? { visiting ? Motion.travel ?? Motion.fade : nil }
}

extension View {
    /// 落到一头时照换面那条走；松手的那次已带着手上的速度，照它的。还拉着时走到哪画到哪。
    func turning(with cue: CueWatch) -> some View {
        let settled = cue.pulled == nil ? cue.face : nil
        return transaction(value: settled) { if settled != nil, $0.animation == nil { $0.animation = cue.turning } }
    }
}

/// 位移只在画的时候加，里面的排版不知道自己挪了。两面都是滚动区：用 `offset` 真挪时，每一帧它们都重算自己的安全边距，Mac 还重算窗口哪里能拖，
/// 一次换面主线程忙三百多毫秒、一半的帧掉了（Instruments 实测）。
nonisolated struct DrawnAt: GeometryEffect {
    var y: CGFloat
    var animatableData: CGFloat { get { y } set { y = newValue } }

    func effectValue(size: CGSize) -> ProjectionTransform { ProjectionTransform(CGAffineTransform(translationX: 0, y: y)) }
}

/// Cue 的话贴着小人头顶往上排（`CueSky.reach`）：空着时天空与小人就是这一页的底，它在说话。
private struct CueWelcomeChat: View {
    @Environment(\.replySeat) private var seat

    var body: some View {
        GeometryReader { room in
            ScrollView {
                CueWelcome(intro: true)
                    .padding(.horizontal, CuePage.inset)
                    .frame(maxWidth: CuePage.readingWidth)
                    .frame(maxWidth: .infinity, minHeight: max(0, room.size.height - max(seat.open, CueSky.reach)), alignment: .bottom)
            }
            .safeAreaPadding(.bottom, max(seat.open, CueSky.reach))
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}
