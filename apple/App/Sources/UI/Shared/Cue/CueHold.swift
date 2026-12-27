import CueStore
import SwiftUI

/// Cue 页的三面：要你定的那几件（Cue 站在云上举着，`CueHold`），对话，它记得的（点开才举起来，`CueMemorySheet`）。
/// 举着的在下，对话在它上面，往上翻就到；记忆盖在此刻这面上，往下拉就放下。先看哪面、什么时候换：`CueWatch.face`。
enum CueFace {
    case hold, talk, memory
}

/// Cue 站在云上，把要你定的顶在头上举给你：先等你的那件在面上，其余叠在它后面，横着一张张翻（`CueDeck`）；面上那张写了多少就多高，往上长。
/// 宽屏的右栏高，页头底下空得下几行时写它最近经手的；手机上留着天。
/// 全定完了留在原处说一句，不自己翻去对话。
struct CueHold: View {
    let thread: CueThread
    /// 上面的对话
    let above: Beyond
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @Environment(\.chatBottomInset) private var replyInset
    @Environment(\.skyGround) private var ground
    @ScaledMetric(relativeTo: .title) private var tallest: CGFloat = 280

    var body: some View {
        let board = services.sessionFeed.board, held = board.held, landed = CueOpening.shared.phase == .open
        GeometryReader { room in
            // 手机横着拿时没有 Cue 站的地方：那一摞在它身前
            let stands = max(replyInset, ground.crown(room.safeAreaInsets.bottom, asleep: workspace.cue.asleep)), roomy = room.size.height - stands >= Self.lift + Self.least + CueDeck.edge
            let below = roomy ? stands : replyInset, space = max(0, room.size.height - below)
            let most = max(Self.least, min(tallest, space - Self.lift - CueDeck.edge))
            ScrollView {
                ZStack(alignment: .bottom) {
                    if held.isEmpty {
                        done.transition(Motion.surface(from: .bottom))
                    } else {
                        VStack(spacing: 0) {
                            let log = ground == .page ? [] : log(in: space - Self.lift - most - CueDeck.edge - Spacing.section)
                            if !log.isEmpty { CueNoteLog(rounds: log, settled: false).padding(.horizontal, Spacing.panel).padding(.top, Spacing.group) }
                            Spacer(minLength: Self.lift)
                            if let off = board.unreachable(at: services.speech) {
                                OnSky { palette in DottedLines(off, alignment: .center).font(Typography.secondary).foregroundStyle(palette.ink) }
                                    .padding(.horizontal, Spacing.panel).padding(.bottom, Spacing.item).transition(.opacity)
                            }
                            CueDeck(held: held, most: most)
                        }
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity).frame(height: space, alignment: .bottom)
                // 冷启动时等它落回云上（`CueOpening`）才举起来
                .offset(y: landed || Motion.reduced ? 0 : Self.rise).opacity(landed ? 1 : 0)
                .animation(Motion.travel ?? Motion.fade, value: landed)
                .animation(Motion.travel, value: held.map(\.id))
                .background { PullPast(edge: .top, pulled: above.pulled) }
            }
            .safeAreaPadding(.bottom, below)
            .animation(Motion.travel, value: below)
            .scrollBounceBehavior(.always)
            .scrollIndicators(.never)
            .overlay(alignment: .bottomTrailing) {
                ChatStepButton(step: .previous, label: workspace.cue.unread > 0 ? "查看对话，有新消息" : "查看对话", dot: workspace.cue.unread > 0, action: above.go)
                    .chatSteps(bottom: replyInset)
            }
            .onChatStep(at: .cue) { if $0 == .previous { above.go() } }
        }
    }

    /// 最近那一段动静的末几条：放得下几条写几条，只剩一条的地方不写。
    private func log(in free: CGFloat) -> [CueNoteRound] {
        let room = min(Self.lines, Int(free / Rail.row))
        guard room > 1, case .notes(let rounds)? = thread.rows.last(where: { if case .notes = $0 { true } else { false } }) else { return [] }
        return rounds.suffix(room)
    }

    private static let lines = 5
    private static let rise: CGFloat = 80
    /// 离页头那句"几件等你"多远
    private static let lift = Spacing.part
    /// 名字一行、那句话一行、去处一颗
    private static let least: CGFloat = 132

    private var done: some View {
        OnSky { palette in Text("没有等你的事").font(Typography.heading).foregroundStyle(palette.ink) }.padding(.bottom, Spacing.section + Spacing.block)
    }
}

/// 叠着的一摞：面上一张，后面最多露两张的下沿。横着一翻，面上的那张滑走，后面的长上来接位；是系统的横滑，跟手、能打断、能往回翻。
/// 后面几张不真的往右排开：各格照常横着排，画的时候挪回原处叠着（`DeckPart`），所以翻到哪、停在哪都归滚动区管。
private struct CueDeck: View {
    let held: [TaskBoard.Held]
    /// 一张最多多高
    let most: CGFloat
    @Environment(Workspace.self) private var workspace
    @State private var front = 0

    /// 后面那几张最多一共露出的下沿，与此刻露出的
    static let edge = 2 * DeckPart.step
    private var peeks: CGFloat { min(CGFloat(held.count - 1) * DeckPart.step, Self.edge) }
    private static let widest: CGFloat = 440

    var body: some View {
        ScrollViewReader { deck in
            cards
                // 上回翻到了后面几张：每次举起来都从先等你的那件看起
                .onChange(of: workspace.cue.face) { _, face in if face == .hold, front > 0, let first = held.first?.id { deck.scrollTo(first) } }
        }
    }

    private var cards: some View {
        ScrollView(.horizontal) {
            DeckRow(front: front, most: most) {
                ForEach(Array(held.enumerated()), id: \.element.id) { index, item in
                    BoardWaitCard(held: item, great: true)
                        .frame(maxWidth: Self.widest)
                        .padding(.horizontal, Spacing.panel)
                        .containerRelativeFrame(.horizontal)
                        .zIndex(Double(-index))
                        .transition(Motion.spatial(.offset(y: -DeckPart.step).combined(with: .opacity)))
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.never)
        .scrollClipDisabled()
        .onScrollGeometryChange(for: Int.self) { $0.containerSize.width > 0 ? Int(($0.contentOffset.x / $0.containerSize.width).rounded()) : 0 } action: { front = $1 }
        .fixedSize(horizontal: false, vertical: true)
        .animation(Motion.nudge, value: front)
        .padding(.bottom, peeks)
        .accessibilityElement(children: .contain)
    }
}

/// 一屏一张横着排开，都照面上那张（`front`）要的高：一句话的收紧，不空着；下沿不动，换一张往上长或缩。
private struct DeckRow: Layout {
    let front: Int
    let most: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let face = subviews[min(max(front, 0), subviews.count - 1)].sizeThatFits(.unspecified)
        // 多给一点：正好等高时，小数的误差会让那句话以为放不下、写小一档（`ViewThatFits`）
        return CGSize(width: face.width * CGFloat(subviews.count), height: min(face.height + 1, most))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = bounds.width / CGFloat(subviews.count)
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX + width * CGFloat(index), y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}

/// 一摞里的一张分两样各自挪回原处叠着：压在后面的纸透着天，字跟着透出来就是一团影子，翻到面上来的那一程才显出来。
/// 纸与字不套在同一个挪动里：外面挪过了，里面再按自己在滚动区里的位置算，看到的已经是挪过的位置。
nonisolated enum DeckPart {
    case sheet, words

    static let step: CGFloat = 15
    private static let shrink = 0.07
    private static let lean = 5.0

    fileprivate func stacked(_ effect: EmptyVisualEffect, _ proxy: GeometryProxy) -> some VisualEffect {
        let page = proxy.bounds(of: .scrollView(axis: .horizontal)) ?? .zero
        let away = page.width > 0 ? (proxy.size.width / 2 - page.midX) / page.width : 0
        let behind = max(away, 0), depth = min(behind, 3)
        let clear = switch self {
        case .sheet: depth <= 2 ? 1 - 0.22 * depth : (3 - depth) * 0.56
        case .words: max(0, 1 - 2 * depth)
        }
        return effect
            .scaleEffect(1 - Self.shrink * depth, anchor: .bottom)
            .rotationEffect(.degrees(min(away, 0) * -Self.lean), anchor: .bottom)
            .offset(x: -behind * page.width, y: depth * Self.step)
            .opacity(clear)
    }
}

extension View {
    func stacked(_ part: DeckPart) -> some View { visualEffect { effect, proxy in part.stacked(effect, proxy) } }
}

#if os(iOS)
extension View {
    /// 举着时名牌让给一句"几件等你"，直接写在天上：Cue 本人就站在底下，页头不再画它的头像。写在页头那颗按钮的标签里。
    func yieldsToHold(_ holding: Bool) -> some View {
        turnFade(!holding).accessibilityHidden(holding) // 合并在按钮的名字里
            .overlay { CueHoldTitle().turnFade(holding).accessibilityHidden(!holding) } // 合并在按钮的名字里
    }
}
#endif

/// Cue 举着什么，写在它头上的天里：几件等你，或记得几件事。
struct CueHoldTitle: View {
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let count = services.sessionFeed.board.held.count, cue = workspace.cue
        ZStack {
            OnSky { palette in
                Text(count > 0 ? String(localized: "\(count) 件等你") : cue.name).font(Typography.title).foregroundStyle(palette.ink).lineLimit(1)
            }
            .turnFade(cue.shown(.hold)).accessibilityHidden(cue.face != .hold) // 合并在按钮的名字里
            CueMemoryTitle().turnFade(cue.shown(.memory)).accessibilityHidden(cue.face != .memory) // 合并在按钮的名字里
        }
        .turning(with: cue)
    }
}
