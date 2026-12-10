import CueStore
import SwiftUI

struct SessionKey: Equatable {
    var text: String
    var project: UUID?
    var limit: Int
    var moment: Speech.Moment
}

struct SessionObservation: ViewModifier {
    let key: SessionKey
    @Binding var data: SessionSearchData?
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    func body(content: Content) -> some View {
        content
            .observing(services.store, id: key, into: $data, onError: workspace.fail) { [key] store in
                try SessionSearchData.read(text: key.text, project: key.project, endedLimit: key.limit, at: key.moment, from: store)
            }
    }
}

struct ListWithPreview: Layout {
    let listWidth: CGFloat
    let minimumWidth: CGFloat
    let maxHeight: CGFloat

    /// 高是列表与预览里高的那一边，不超过 `maxHeight` 与给的高：只有几行建议时面板不留下面一大片空白。
    /// 面板上沿钉在窗口上方（`BareStage`），随结果多少往下长、往上收，搜索框不动。
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let size = proposal.replacingUnspecifiedDimensions(by: CGSize(width: minimumWidth, height: 300))
        guard subviews.count == 2 else { return size }
        let wide = size.width >= minimumWidth, list = wide ? listWidth : size.width
        let tallest = max(
            subviews[0].sizeThatFits(ProposedViewSize(width: list, height: nil)).height,
            wide ? subviews[1].sizeThatFits(ProposedViewSize(width: size.width - list, height: nil)).height : 0)
        return CGSize(width: size.width, height: min(size.height, maxHeight, tallest))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        guard subviews.count == 2 else { return }
        let wide = bounds.width >= minimumWidth
        let list = wide ? listWidth : bounds.width
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: list, height: bounds.height))
        subviews[1].place(
            at: CGPoint(x: bounds.minX + list, y: bounds.minY),
            proposal: ProposedViewSize(width: wide ? bounds.width - list : 0, height: bounds.height))
    }
}

extension View {
    /// 单击选中、双击打开（同访达）：双击与单击并列识别——单击排在双击后面时要等过双击间隔才选中，点下去顿半拍。触屏没有"选中了再打开"这一步，点一下就打开。
    func picks(_ select: @escaping () -> Void, open: @escaping () -> Void) -> some View {
        #if os(macOS)
        onTapGesture(perform: select).simultaneousGesture(TapGesture(count: 2).onEnded(open))
        #else
        onTapGesture(perform: open)
        #endif
    }
}
