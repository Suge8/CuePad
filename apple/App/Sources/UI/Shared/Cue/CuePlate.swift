import SwiftUI

struct PlateStyle {
    let width: CGFloat?
    let height: CGFloat
    /// 只有名字一行时至少多高：与旁边的钮一样
    let slim: CGFloat
    let face: CGFloat
    let inset: CGFloat
    let nameGap: CGFloat
    let lineGap: CGFloat
    let name: Font
    let line: Font
    let largestType: DynamicTypeSize

    #if os(iOS)
    static let fill = PlateStyle(
        width: nil, height: CueHeader.height, slim: FloatingHeaderLayout.height, face: 48, inset: (CueHeader.height - 48) / 2, nameGap: 12, lineGap: 1,
        name: Typography.cueCardName, line: Typography.secondary, largestType: .xLarge)
    static let compact = PlateStyle(
        width: 244, height: CueHeader.height, slim: FloatingHeaderLayout.height, face: 40, inset: 8, nameGap: 10, lineGap: 2,
        name: Typography.cueCardNameCompact, line: Typography.caption, largestType: FloatingHeaderLayout.largestType)
    #else
    static let column = PlateStyle(
        width: 292, height: 52, slim: Chrome.control, face: 44, inset: 4, nameGap: 10, lineGap: 1,
        name: Typography.cueCardName, line: Typography.secondary, largestType: .large)
    #endif
}

struct CuePlate: View {
    let card: Bool
    let style: PlateStyle
    var reserve: CGFloat = 0
    var opens: Bool?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        let cue = workspace.cue
        let full = CueAvatar.Size.card.side
        let side = card ? full : style.face
        let home = card || cue.home
        let status = CueStatus(workspace), memory = cue.shown(.memory)
        PlateLayout(progress: card ? 1 : 0, home: home ? 1 : 0, lined: status == nil ? 0 : 1, memory: memory, style: style, reserve: reserve) {
            CueAvatar(cue.beat, size: .card, plate: false, cue: cue)
                .scaleEffect(side / full)
                .frame(width: side, height: side)
                .relaySpot(cue: home ? .header : nil)
                // 走时先没了名牌再收：一样快的话它被收进来的边推着压到字上
                .animation(home ? Motion.travel ?? Motion.fade : Motion.yield) { $0.scaleEffect(home || Motion.reduced ? 1 : 0.4, anchor: .bottom).opacity(home ? 1 : 0) }
            HStack(spacing: Spacing.glyph) {
                Text(cue.name).font(style.name).foregroundStyle(palette.ink).lineLimit(1)
                if let opens { DisclosureChevron(open: opens) }
            }
            // 名牌的玻璃底下是天，不是纸（`Palette.afloat`）
            Group {
                CueStatusLine(status: status, font: style.line).turnFade(1 - memory).accessibilityHidden(cue.face == .memory) // 合并在按钮的名字里
                CueMemoryCount(font: style.line).foregroundStyle(palette.ink2).turnFade(memory).accessibilityHidden(cue.face != .memory) // 合并在按钮的名字里
            }
            .lineLimit(1).environment(\.afloat, true).turning(with: cue)
        }
        .turning(with: cue)
        .dynamicTypeSize(...style.largestType)
        .contentShape(.rect)
        .animation(Motion.nudge, value: status)
        .animation(Motion.travel ?? Motion.fade, value: home)
        .accessibilityElement(children: .combine)
    }
}

/// 它不在名牌里时（`CueWatch.home`）名牌收成刚好包住字的一颗，还在正中：留着它那么宽的话左边空一截，没有第二行还留着两行高的话底下空一截。
private struct PlateLayout: Layout {
    /// 长开成板几成、它在名牌里几成、第二行在几成、写的是记忆几成（那时一直有第二行）
    var progress, home, lined, memory: CGFloat
    let style: PlateStyle
    let reserve: CGFloat

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(.init(progress, home), .init(lined, memory)) }
        set { (progress, home, lined, memory) = (newValue.first.first, newValue.first.second, newValue.second.first, newValue.second.second) }
    }

    /// 给字的宽正好等于它要的宽时，差一点小数就冒省略号
    private static let slack: CGFloat = 1
    /// 收短时字两边各留多少
    private static let hug: CGFloat = 24
    private static let trailing: CGFloat = 16
    private static let cardGap = Spacing.item
    private static let cardTop: CGFloat = 18
    private static let cardBottom: CGFloat = 2
    private static let turn: CGFloat = 0.5

    private struct Frame {
        var size: CGSize
        var avatar: CGPoint, radius: CGFloat
        var name: CGPoint, status: CGPoint, memory: CGPoint
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    private func collapsed(_ width: CGFloat?) -> CGFloat { style.width ?? width ?? 0 }

    private func column(_ width: CGFloat?) -> ProposedViewSize {
        let full = collapsed(width), beside = style.inset + Self.trailing + reserve + style.face + style.nameGap
        return ProposedViewSize(width: max(full - Self.lerp(2 * (Self.hug + reserve), beside, home), 0), height: nil)
    }

    /// 收短、撑开的半路上宽由外面几层各量一遍，越量越窄：这时字照自己要的宽，不冒省略号
    private func lines(_ width: CGFloat?, _ text: LayoutSubview) -> ProposedViewSize {
        let column = column(width)
        return home == 0 || home == 1 ? column : ProposedViewSize(width: max(column.width ?? 0, text.sizeThatFits(.unspecified).width), height: nil)
    }

    private func frame(width: CGFloat?, _ subviews: Subviews) -> Frame {
        let p = min(max(progress, 0), 1)
        let name = subviews[1].sizeThatFits(lines(width, subviews[1])), status = subviews[2].sizeThatFits(lines(width, subviews[2])), count = subviews[3].sizeThatFits(lines(width, subviews[3]))
        // 两样同一种字、一样高；记的条数一直排着，没有第二行时也量得到它该多高
        let second = Self.lerp(lined, 1, memory), line = second * (style.lineGap + count.height)
        let words = name.height + line, widest = max(name.width, Self.lerp(lined * status.width, count.width, memory))
        let pad = max(0, style.height - name.height - style.lineGap - count.height)
        let height = Self.lerp(min(style.height, max(style.slim, words + pad)), style.height, home)
        let small = style.face / 2, large = CueAvatar.Size.card.side / 2
        let start = Self.lerp(min(widest.rounded(.up) + Self.slack + 2 * (Self.hug + reserve), collapsed(width)), collapsed(width), home)
        let full = max(width ?? start, start)
        let w = Self.lerp(start, full, p)
        let radius = Self.lerp(small, large, p)
        let center = CGPoint(
            x: Self.lerp(style.inset + small, w / 2, p),
            y: Self.lerp(height / 2, Self.cardTop + large, p))
        let down = Motion.smooth(p / Self.turn), across = Motion.smooth((p - Self.turn) / (1 - Self.turn))
        let top = Self.lerp(center.y - words / 2, center.y + radius + Self.cardGap, down)
        let clear = Self.lerp(0, style.inset + style.face + style.nameGap, home)
        func rest(_ width: CGFloat) -> CGFloat {
            max(clear, min((start - width) / 2, start - reserve - Self.trailing - width))
        }
        let nameAt = CGPoint(x: Self.lerp(rest(name.width), center.x - name.width / 2, across), y: top)
        func below(_ width: CGFloat) -> CGPoint {
            CGPoint(x: Self.lerp(rest(width), center.x - width / 2, across), y: top + name.height + style.lineGap)
        }
        let cardHeight = Self.cardTop + 2 * large + Self.cardGap + words + Self.cardBottom
        let h = max(Self.lerp(height, cardHeight, p), top + words + Self.cardBottom)
        return Frame(size: CGSize(width: w, height: h), avatar: center, radius: radius, name: nameAt, status: below(status.width), memory: below(count.width))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frame(width: proposal.width, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let f = frame(width: proposal.width, subviews)
        let origin = CGPoint(x: bounds.midX - f.size.width / 2, y: bounds.minY)
        subviews[0].place(at: CGPoint(x: origin.x + f.avatar.x, y: origin.y + f.avatar.y), anchor: .center, proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: origin.x + f.name.x, y: origin.y + f.name.y), anchor: .topLeading, proposal: lines(proposal.width, subviews[1]))
        subviews[2].place(at: CGPoint(x: origin.x + f.status.x, y: origin.y + f.status.y), anchor: .topLeading, proposal: lines(proposal.width, subviews[2]))
        subviews[3].place(at: CGPoint(x: origin.x + f.memory.x, y: origin.y + f.memory.y), anchor: .topLeading, proposal: lines(proposal.width, subviews[3]))
    }
}
