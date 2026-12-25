import CueStore
import SwiftUI

struct CuePage: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @State private var thread: CueThread?
    @State private var follow = ChatFollow()
    @State private var opened: PreviewOpening?
    @State private var seen: [UUID: Date] = [:]
    @State private var reveals = RevealLedger()

    static let readingWidth = Spacing.reading
    static let inset = Spacing.page

    private var cue: CueWatch { workspace.cue }
    private var catchingUp: Bool { services.syncing.isCatchingUp(on: cue.hostID) }
    var body: some View {
        page
            .background { CueSky(cue: cue, perched: thread?.rows.isEmpty == true) }
            .environment(\.skyPage, true)
            .observing(services.store, into: $thread, onError: workspace.fail) { try CueThread.read(from: $0) }
            .previewPresenter($opened, reply: .cue)
            .panel(isPresented: Bindable(cue).showsMemory) { CueMemoryPage() }
            .panel(isPresented: Bindable(cue).showsSchedules) { CueSchedulePage() }
            .modifier(CueViewing(thread: thread, catchingUp: catchingUp, seen: $seen, follow: $follow))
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
                .padding(.horizontal, Self.inset)
                .frame(maxWidth: Self.readingWidth)
        }
        .underGlass()
    }
    #else
    private var page: some View {
        FloatingReply {
            chat
        } reply: {
            bottom()
                .padding(.horizontal, Spacing.group)
                .frame(maxWidth: Self.readingWidth)
        }
        .scrollDismissesKeyboard(.interactively)
        .floatingHeader(.verbatim(cue.name), height: CueHeader.height) { CueHeader() }
    }
    #endif

    #if os(macOS)
    private let railInset: CGFloat = 0
    #else
    private var railInset: CGFloat { workspace.layout == .narrow ? SessionSpine.reach + Spacing.item - Self.inset : 0 }
    #endif

    /// 读不出来时也排一个真的视图：读库的订阅挂在页上，等视图出现才启动。
    @ViewBuilder private var chat: some View {
        Group {
            if let thread, !thread.rows.isEmpty {
                conversation(thread).transition(.identity)
            } else if thread != nil {
                CueWelcomeChat().padding(.horizontal, railInset).transition(.asymmetric(insertion: .identity, removal: .opacity))
            } else {
                Color.clear
            }
        }
        // 说出第一句时它带你的那几句与右边那几下淡出，不在一帧里换成对话；对话照它自己的出场（发出的那句从输入框飞进来）
        .animation(Motion.fade, value: thread?.rows.isEmpty)
    }

    private func conversation(_ thread: CueThread) -> some View {
        let rows = thread.rows
        return ChatColumn(
            followKey: FollowKey(thread, live: cue.presence.shown != nil), readingWidth: Self.readingWidth, inset: Self.inset + railInset, follow: $follow,
            place: .cue, mine: thread.mine, ids: rows.map(\.id), paging: Self.paging(thread),
            holding: catchingUp
        ) { window in
            let last = rows.last?.id, resting = cue.presence.shown == nil
            let lastYou = thread.messages.last { $0.author == .known(.you) }?.id
            ChatStack(spacing: 0) {
                ChatSegments(items: rows, window: window, size: Self.segment, spare: Self.spare, arrivesLate: { CueRow.arrives($0, swapsInPlace: services.cueOnDutyHere) }) { items in
                    CueSegment(rows: items.map { item in
                        CueRow(
                            row: item, shots: thread.shots[item.id] ?? [],
                            joined: thread.joined.contains(item.id),
                            stamp: thread.stamps[item.id], delivered: item.id == lastYou,
                            unread: thread.unread.contains(item.id), settled: item.id != last,
                            bar: thread.rounds.bar(under: item.id, resting: resting, last: last),
                            acts: thread.joinedBelow.contains(item.id) ? .menu : .platform, opened: $opened, seen: $seen)
                    })
                    .equatable()
                }
                CueEnding(newestSaid: thread.messages.last { $0.author == .known(.cue) }?.createdAt, joined: rows.last?.speaker == .leading,
                    taken: thread.rounds.latest != nil && thread.rounds.latest == last ? MessageBar.taken : 0)
            }
            .reveals(reveals)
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

    private func bottom() -> some View {
        VStack(spacing: 0) {
            if let thread, !thread.rows.isEmpty, !cue.canHear {
                CueWelcome(intro: false).fixedSize(horizontal: false, vertical: true).padding(.bottom, Spacing.item).transition(.opacity)
            }
            #if os(macOS)
            CueVoicePanel()
            #endif
            if !calling, cue.canHear || workspace.layout == .narrow {
                CueComposer(style: .page, takesFocusRequests: true, sent: { follow.sent() })
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .animation(Motion.fade, value: cue.canHear)
        .animation(Motion.fade, value: calling)
    }

    private var calling: Bool {
        #if os(macOS)
        workspace.voiceViewState.presentation().activeHere
        #else
        false
        #endif
    }
}

/// Cue 的话贴着小人头顶往上排（`CueSky.reach`）：空着时天空与小人就是这一页的底，它在说话。
private struct CueWelcomeChat: View {
    @Environment(\.chatBottomInset) private var replyInset

    var body: some View {
        GeometryReader { room in
            ScrollView {
                CueWelcome(intro: true)
                    .padding(.horizontal, CuePage.inset)
                    .frame(maxWidth: CuePage.readingWidth)
                    .frame(maxWidth: .infinity, minHeight: max(0, room.size.height - max(replyInset, CueSky.reach)), alignment: .bottom)
            }
            .safeAreaPadding(.bottom, max(replyInset, CueSky.reach))
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}
