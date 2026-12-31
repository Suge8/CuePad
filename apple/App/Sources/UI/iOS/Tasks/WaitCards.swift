#if os(iOS)
import CueStore
import SwiftUI

/// 总览里等你的几件：有源头断了时它最大、其余都小（`OutageCard`）；没有时最急的那张占满一行、字最大，其余两张一排，单出来的一张占满一行。放不下的收成一条（`Overflow`），与先放着的（`LaterStack`）排在同一行。
/// 否决过：横着一张张翻（后面几件要滑才看得到）、浪横贯整屏不要卡（看不出能点）。
struct WaitCards: View {
    /// 断了、要他动手的几处，排在最前，一处占满一行
    let outages: [Outage]
    let ready: [TaskBoard.Held]
    let later: [TaskBoard.Held]
    @State private var open = false
    @Environment(Workspace.self) private var workspace
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let rest = ready.count - 1, shown = Overflow.shown(rest, open: open), hidden = ready.dropFirst(1 + shown)
        VStack(alignment: .leading, spacing: Spacing.item) {
            ForEach(outages) { OutageCard(outage: $0, look: .lead(alone: outages.count == 1 && ready.isEmpty)).transition(.opacity) }
            WaitGrid(paired: !typeSize.isAccessibilitySize) {
                ForEach(Array(ready.prefix(1 + shown).enumerated()), id: \.element.id) { index, held in
                    BoardWaitCard(held: held, look: index > 0 || !outages.isEmpty ? .small : .lead(alone: rest == 0), parking: workspace.parking)
                        .boardFlight(held.id, flies: false).benchSpot(held.id)
                        .boardDraggable(.task(held.item.id), flight: held.id, session: held.session.sessionID)
                        .transition(.opacity)
                        .zIndex(index == 0 ? 1 : 0)
                }
            }
            LaterStack(held: later) {
                if Overflow.hides(rest) {
                    OverflowButton(hidden: hidden.count, open: $open) { WaitMarks(held: Array(hidden.prefix(3))) }
                        .padding(.horizontal, Spacing.group).frame(minHeight: ControlSize.target).paper(cornerRadius: Radius.sheet)
                }
            }
            .zIndex(-1)
        }
    }
}

/// 收着的那几件是谁在等、什么状态
private struct WaitMarks: View {
    let held: [TaskBoard.Held]
    @Environment(Workspace.self) private var workspace

    var body: some View {
        HStack(spacing: Spacing.tight) {
            ForEach(held) { AgentGrain(agent: $0.session.agent, shown: workspace.shown($0.agent)) }
        }
    }
}

/// 头一张占满一行，其余两张一排、同排一样高，单出来的占满；辅助字号下一张一排。同一张卡从后面挪到最前面是同一个视图在换位。
private struct WaitGrid: Layout {
    let paired: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        return CGSize(width: width, height: frames(width, subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(proposal.width ?? 0, subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        var frames: [CGRect] = [], top: CGFloat = 0, index = 0
        while index < subviews.count {
            let pairs = index > 0 && index + 1 < subviews.count && paired, row = pairs ? 2 : 1
            let wide = (width - CGFloat(row - 1) * Spacing.item) / CGFloat(row)
            let height = subviews[index..<index + row].map { $0.sizeThatFits(ProposedViewSize(width: wide, height: nil)).height }.max()!
            frames += (0..<row).map { CGRect(x: CGFloat($0) * (wide + Spacing.item), y: top, width: wide, height: height) }
            top += height + Spacing.item
            index += row
        }
        return frames
    }
}
#endif
