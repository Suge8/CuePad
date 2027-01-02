import CueStore
import SwiftUI

/// Cue 页的三面：要你定的那几件（Cue 站在卡上，`CueHold`），对话，它记得的（点开才举起来，`CueMemorySheet`）。
/// 举着的在下，对话在它上面，往上翻就到；记忆盖在此刻这面上，往下拉就放下。先看哪面、什么时候换：`CueWatch.face`。
enum CueFace {
    case hold, talk, memory
}

/// Cue 站在要你定的那张卡上：先等你的那件在面上，其余叠在它后面，横着一张张翻（`CueDeck`）；面上那张写了多少就多高，它跟着高低走（`CueOnCard`）。
/// 否决过它在底下把卡顶在头上：几件等你时头顶被卡盖住，卡又离拇指远。
/// 宽屏的右栏高，页头底下空得下几行时写它最近经手的；手机上留着天。
/// 全定完了留在原处说一句，不自己翻去对话。
struct CueHold: View {
    /// 对话里最近那一段动静
    let notes: CueNotes?
    /// 上面的对话
    let above: Beyond
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @Environment(\.replySeat) private var seat
    @PageActive private var active
    @Environment(\.skyGround) private var ground
    @ScaledMetric(relativeTo: .title) private var tallest: CGFloat = 280

    var body: some View {
        let replyInset = seat.open(shown: active)
        let held = workspace.lineup.held.filter { !$0.later }, outages = workspace.lineup.outages, empty = held.isEmpty && outages.isEmpty, landed = CueOpening.shared.phase == .open
        GeometryReader { room in
            let below = empty ? replyInset : replyInset + Spacing.block, space = max(0, room.size.height - below)
            let most = max(Self.least, min(tallest, space - Self.lift - CueDeck.edge))
            ScrollView {
                ZStack(alignment: .bottom) {
                    if empty {
                        CueRest()
                            // 最后一件刚定完：等它升到位再说话
                            .transition(.asymmetric(insertion: .opacity.animation(Motion.fade.delay(0.25)), removal: .opacity))
                    } else {
                        VStack(spacing: 0) {
                            let log = ground == .page ? nil : log(in: space - Self.lift - most - CueDeck.edge - Spacing.section - CueOnCard.tall(CueSky.side))
                            if let log { CueNoteLog(notes: log, settled: false).padding(.horizontal, Spacing.panel).padding(.top, Spacing.group) }
                            CueOnCard(lift: Self.lift) {
                                CueDeck(outages: outages, held: held, most: most)
                                Color.clear.anchorPreference(key: CueStandKey.self, value: .bounds) { CueStand(place: $0) }
                            }
                        }
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity).frame(height: space, alignment: .bottom)
                // 冷启动时等它落下来（`CueOpening`）才升起来
                .offset(y: landed || Motion.reduced ? 0 : Self.rise).opacity(landed ? 1 : 0)
                .animation(Motion.travel ?? Motion.fade, value: landed)
                .background { PullPast(edge: .top, pulled: above.pulled) }
            }
            .transaction { [active] in if !active { $0.animation = nil } }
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

    /// 最近那一段动静的末几件，等他的那几件底下举着、不写：放得下几件写几件，只剩一件的地方不写。
    private func log(in free: CGFloat) -> CueNotes? {
        let room = min(Self.lines, Int(free / CueMatterRow.height))
        guard room > 1, let notes else { return nil }
        let waiting = workspace.lineup.held.waiting(notes.matters)
        let shown = Set(notes.matters.map(\.id).filter { !waiting.contains($0) }.suffix(room))
        return notes.only { shown.contains($0.id) }
    }

    private static let lines = 5
    private static let rise: CGFloat = 80
    /// 离页头的名牌多远
    private static let lift = Spacing.part
    /// 名字一行、那句话一两行
    private static let least: CGFloat = 96
}

/// 卡与站在它上面的 Cue 上下挨着、合成一块摆在这一片里：不盖着彼此，位置由那张卡此刻多高推出来。
/// 放不下它时（卡长、键盘上来、手机横着拿）它先变小，小到看不清就让开。
private struct CueOnCard: Layout {
    /// 头顶离上沿至少多远
    let lift: CGFloat

    private static let widest = CueAvatar.Size.stage.side, tier = CueLine.Tier(side: widest)
    private static let ground = tier.ground, crown = tier.crown(.waiting)
    /// 脚底比 `ground` 低多少（占边长）：那条线是踩进云里用的，踩在卡上要整只脚都露着
    private static let soles: CGFloat = 0.092
    private static let least: CGFloat = 80
    /// 剩下的空，几成留在底下：整块往中间收，又还在拇指够得着的地方；够的话先让出右下角那一步
    private static let share = 0.26, steps: CGFloat = 44, most: CGFloat = 110

    /// 那么大的它从头顶到脚多高
    static func tall(_ side: CGFloat) -> CGFloat { side * (ground + soles - crown) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let card = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)).height
        let free = bounds.height - card - lift, fits = min(Self.widest, free / Self.tall(1)), side = fits < Self.least ? 0 : fits
        let spare = max(0, free - Self.tall(side)), top = bounds.maxY - min(max(spare * Self.share, min(spare, Self.steps)), Self.most) - card
        subviews[0].place(at: CGPoint(x: bounds.minX, y: top), proposal: ProposedViewSize(width: proposal.width, height: card))
        subviews[1].place(at: CGPoint(x: bounds.midX, y: top + side * (1 - Self.ground - Self.soles)), anchor: .bottom, proposal: ProposedViewSize(width: side, height: side))
    }
}

/// 叠着的一摞：面上一张，后面最多露两张的下沿。横着一翻，面上的那张滑走，后面的长上来接位；是系统的横滑，跟手、能打断、能往回翻。
/// 后面几张不真的往右排开：各格照常横着排，画的时候挪回原处叠着（`DeckPart`），所以翻到哪、停在哪都归滚动区管。
private struct CueDeck: View {
    let outages: [Outage]
    let held: [TaskBoard.Held]
    /// 一张最多多高
    let most: CGFloat
    @Environment(Workspace.self) private var workspace
    @State private var front = 0

    /// 后面那几张最多一共露出的下沿，与此刻露出的
    static let edge = 2 * DeckPart.step
    private var peeks: CGFloat { min(CGFloat(outages.count + held.count - 1) * DeckPart.step, Self.edge) }
    private static let widest: CGFloat = 440

    var body: some View {
        ScrollViewReader { deck in
            cards
                // 上回翻到了后面几张：每次举起来都从先等你的那件看起
                .onChange(of: workspace.cue.face) { _, face in if face == .hold, front > 0 { deck.scrollTo(Self.first) } }
        }
    }

    private func part(_ card: some View, at index: Int) -> some View {
        card
            .frame(maxWidth: Self.widest)
            .padding(.horizontal, Spacing.panel)
            .containerRelativeFrame(.horizontal)
            .background(alignment: .leading) { if index == 0 { Color.clear.frame(width: 1).id(Self.first) } }
            .zIndex(Double(-index))
            .transition(Motion.spatial(.offset(y: -DeckPart.step).combined(with: .opacity)))
    }

    private static let first = "first"

    private var cards: some View {
        ScrollView(.horizontal) {
            DeckRow(front: front, most: most) {
                ForEach(Array(outages.enumerated()), id: \.element.id) { index, outage in
                    part(OutageCard(outage: outage, look: .held), at: index)
                }
                ForEach(Array(held.enumerated()), id: \.element.id) { index, item in
                    part(BoardWaitCard(held: item, look: .held, parking: workspace.parking), at: outages.count + index)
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
