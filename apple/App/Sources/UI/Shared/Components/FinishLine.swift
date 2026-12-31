import CueStore
import SwiftUI

/// 对话里做完了一件事的地方：哪件、几点、结论。从那件任务点进来就停在这里，亮一下、勾重新写一笔。
struct FinishLine: View {
    let task: FinishedTask
    @State private var drawn: CGFloat = 1
    @Environment(\.palette) private var palette
    @Environment(\.chatHighlight) private var highlight

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                CheckStroke().trim(from: 0, to: drawn)
                    .stroke(palette.replied, style: StrokeStyle(lineWidth: Self.side / 9, lineCap: .round, lineJoin: .round))
                    .frame(width: Self.side, height: Self.side).alignmentGuide(.firstTextBaseline) { $0[.bottom] - Self.sink }
                    .readerHidden(true)
                Text(unwidowed: title).font(Typography.reading).foregroundStyle(palette.ink)
                Spacer(minLength: Spacing.item)
                Text(verbatim: ChatTime.stamp(task.at)).font(Typography.caption).foregroundStyle(palette.ink3)
            }
            if !task.evidence.isEmpty {
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    ForEach(task.evidence, id: \.self) { Text(verbatim: $0.textGlyphs).font(Typography.secondary).foregroundStyle(palette.ink2) }
                }
                .padding(.leading, Self.lead)
            }
        }
        .padding(.vertical, Spacing.group)
        .background {
            if let lit = highlight[task.id] { RoundedRectangle(cornerRadius: Radius.block).fill(palette.repliedWash).padding(.horizontal, -Spacing.item).lights(lit) }
        }
        .padding(.top, Spacing.tight)
        .overlay(alignment: .top) { palette.hair.frame(height: 1) }
        .padding(.top, Spacing.item)
        .accessibilityElement(children: .combine)
        .onChange(of: highlight[task.id]) { was, lit in
            guard was != true, lit == true, !Motion.reduced else { return }
            drawn = 0
            withAnimation(Motion.Write.stroke) { drawn = 1 }
        }
    }

    private var title: String {
        task.nth.map { String(localized: "第 \($0) 步「\(task.name)」已完成") } ?? String(localized: "「\(task.name)」已完成")
    }

    private static let side: CGFloat = 18
    /// 勾的图形比字的基线低一点才居中
    private nonisolated static let sink: CGFloat = 3
    /// 结论与名字同一条竖线起
    static let lead = side + Spacing.item
}
