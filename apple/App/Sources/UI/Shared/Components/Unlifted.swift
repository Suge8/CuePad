import SwiftUI

/// 整段上滑时留在原处的一块（`holds`：它排在末尾、屏上的位置不随这次长高变）。要自己的一层才能单独加动画，SwiftUI 的视图没有，
/// 所以里面另起一棵树（宿主视图）。系统给的环境（外观、对比度、字号、无障碍）它自己从系统拿，一直是新的；界面树上设的带不进去，
/// 只把循环动效要看的这一页在不在前台（`PageActivity`，开合不换它）带进去，别的要用也按值传（子代理读数的悬停、开合）。否决过把外面整份环境抄进去：只在内容变了时才重抄，
/// 运行中切深浅色里面停在旧外观（深色底上压着浅色界面的墨，角色旁那行字整行看不见）；SwiftUI 只在读过的那几项变了时才重算，整份环境当不成输入。
/// 里面认不到外面的滚动区与命名坐标空间：按它们量的（在不在可见区、在内容里的位置）挂在这一块外面；
/// 外面的动画事务也带不进去，里面要动的按值挂动画。不接点按、高由外面定。
/// 只给不被新内容穿过的那一块用：新的一条是从终位下方滑上来的，途中经过的地方有留在原处的东西就叠在一起（末尾的子代理那一行就不能留：回答逐行显出来时一直在滑）。
struct Unlifted<Content: View>: View {
    let holds: Bool
    @ViewBuilder let content: Content
    @Environment(\.chatLift) private var lift
    @Environment(\.pageActivity) private var activity

    var body: some View { Host(lift: lift, holds: holds, rooted: Rooted(content: content, activity: activity)) }

    fileprivate struct Host {
        let lift: ContentLift?
        let holds: Bool
        let rooted: Rooted
    }

    fileprivate struct Rooted: View {
        let content: Content
        let activity: PageActivity

        var body: some View {
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .environment(\.pageActivity, activity)
                .modifier(PaletteProvider())
        }
    }
}

#if os(iOS)
extension Unlifted.Host: UIViewRepresentable {
    func makeCoordinator() -> UIHostingController<Unlifted.Rooted?> { UIHostingController(rootView: nil) }

    func makeUIView(context: Context) -> UIView {
        let host = context.coordinator
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        return host.view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.rootView = rooted
        lift?.hold(view, still: holds)
    }

    // 宿主视图有自己的固有宽（里面内容的理想宽）、不肯被压窄：不照外面给的宽排的话，里面的字一长就整行冲出屏幕、不截断
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions() }
}
#else
extension Unlifted.Host: NSViewRepresentable {
    final class Surface: NSHostingView<Unlifted.Rooted?> {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Surface {
        let host = Surface(rootView: nil)
        host.safeAreaRegions = []
        host.sizingOptions = []
        return host
    }

    func updateNSView(_ host: Surface, context: Context) {
        host.rootView = rooted
        lift?.hold(host, still: holds)
    }
}
#endif
