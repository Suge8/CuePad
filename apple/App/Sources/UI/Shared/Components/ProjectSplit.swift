import CueStore
import SwiftUI

struct ProjectSplit<Content: View>: View {
    var project: Project?
    let gap: CGFloat
    @ViewBuilder let content: Content
    @State private var side: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.part) {
            if let project { ProjectCoverImage(project).frame(height: 96).clipShape(.rect(cornerRadius: Radius.sheet)) }
            ProjectColumns(gap: gap, side: side) { content }
        }
            .onGeometryChange(for: Bool.self) { $0.size.width >= ProjectColumns.sideBySide } action: { side = $0 }
            .animation(Motion.travel, value: side)
            // 换排法时字当场按新的宽排好：系统默认把每一段字逐帧从旧的排法插值过去、每帧在 CPU 上重画，卡多的项目滑的这半秒主线程一直占满
            .contentTransition(.identity)
    }
}

struct ProjectColumns: Layout {
    var gap: CGFloat
    var side: Bool?

    static let sideBySide: CGFloat = 1000
    private static let gutter: CGFloat = 40

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: width(proposal), height: frames(subviews, width: width(proposal)).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(subviews, width: width(proposal))) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(width: frame.width, height: nil))
        }
    }

    private func width(_ proposal: ProposedViewSize) -> CGFloat { proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? Self.sideBySide }

    private func frames(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        if subviews.count == 2, side ?? (width >= Self.sideBySide) {
            let lead = min(400, max(320, width * 0.3)), rest = width - lead - Self.gutter
            return [
                CGRect(x: 0, y: 0, width: lead, height: subviews[0].sizeThatFits(ProposedViewSize(width: lead, height: nil)).height),
                CGRect(x: lead + Self.gutter, y: 0, width: rest, height: subviews[1].sizeThatFits(ProposedViewSize(width: rest, height: nil)).height),
            ]
        }
        var y: CGFloat = 0
        return subviews.map { subview in
            let height = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            defer { y += height + gap }
            return CGRect(x: 0, y: y, width: width, height: height)
        }
    }
}
