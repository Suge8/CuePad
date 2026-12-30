#if os(macOS)
import AppKit
import SwiftUI

/// 写一句的那一条：问的是哪张卡就盖在它写名字的地方，同访达里改名；不问哪张卡（菜单里新建）、那张卡没画出来（滚出去了）就贴着指针，刚在那里点了菜单、放下。
struct LineSlot: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        ZStack {
            if let ask = workspace.line.ask { Placed(ask: ask).id(ask.id).transition(.opacity) }
        }
        .animation(Motion.fade, value: workspace.line.ask?.id)
    }
}

private struct Placed: View {
    enum Place { case card, pointer(Spot) }

    let ask: LineAsk
    @State private var place: Place?
    @Environment(Workspace.self) private var workspace

    var body: some View {
        GeometryReader { proxy in
            switch place {
            case .card:
                let card = workspace.line.card ?? .zero, origin = proxy.frame(in: .global).origin
                LineInput(ask).padding(Spacing.item)
                    .frame(width: card.width, height: card.height, alignment: .bottom)
                    .offset(x: card.minX - origin.x, y: card.minY - origin.y)
            case .pointer(let spot): Anchored(spot: spot, gap: Spacing.block) { LineInput(ask).frame(width: LineInput.width) }
            case nil: Color.clear.allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
        .task {
            // 那张卡这一帧才知道问的是它，排完报来自己在哪（`answersHere`）
            await NextFrame.wait()
            place = workspace.line.card == nil ? .pointer(pointer) : .card
        }
    }

    private var pointer: Spot {
        guard let window = NSApp.mainWindow, let content = window.contentView else { return Spot(point: .zero) }
        let at = content.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return Spot(point: CGPoint(x: at.x, y: content.isFlipped ? at.y : content.bounds.height - at.y))
    }
}

extension View {
    /// 问的是这张卡时，写的那一条就盖在它底边上。
    func answersHere(_ card: UUID) -> some View { background { AskedCard(card: card) } }
}

private struct AskedCard: View {
    let card: UUID
    @Environment(Workspace.self) private var workspace

    var body: some View {
        if workspace.line.ask?.card == card {
            Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { workspace.line.card = $0 }
        }
    }
}

struct Spot: Equatable {
    var point: CGPoint
    var columns: ClosedRange<CGFloat> = -.infinity ... .infinity
}

/// 摆在 `spot` 底下，放不下就放上面；左右不出界。
struct Anchored: Layout {
    let spot: Spot

    let gap: CGFloat
    private static let margin = Spacing.item

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let size = child.sizeThatFits(.unspecified), point = spot.point
        let left = max(spot.columns.lowerBound, Self.margin), right = min(spot.columns.upperBound, bounds.width - Self.margin)
        let x = max(left, min(point.x - size.width / 2, right - size.width))
        let below = point.y + gap + size.height <= bounds.height - Self.margin
        let y = below ? point.y + gap : max(Self.margin, point.y - gap - size.height)
        child.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), proposal: ProposedViewSize(size))
    }
}
#endif
