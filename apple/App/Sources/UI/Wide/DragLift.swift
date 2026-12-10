#if os(iOS)
import SwiftUI

/// 触屏上拖的是谁、何时起止。SwiftUI 在 iOS 只从 27 起报拖的起止（`onDragSessionUpdated`），落点自己只收得到拖进拖出与放下：拖到别处放下或取消时它收不到。
/// 拖的那一头在系统向它要拖的东西时登记是谁（`carry`，`.draggable` 的内容是拖起那一刻才取的）；起止由 UIKit 的落点接收器报：拖进它算开始，
/// 拖结束时 UIKit 对每个见过这一场的接收器都报一次结束（UIDropInteraction.h 的 `sessionDidEnd`），放在哪、取消都收得到。
/// 接收器是宽屏的块（`WideColumnController`）与页里落点所在托管视图上的 `DropRelay`。
enum DragLift {
    private struct Lifted {
        let wide: WideDrag
        let workspace: Workspace
        let also: (Bool) -> Void
    }

    private static var lifted: Lifted?
    private static var held: (session: ObjectIdentifier, lifted: Lifted)?

    /// 原样交回 `payload`：写在 `.draggable(…)` 的括号里，拖起时才执行。
    static func carry<T>(_ payload: T, as wide: WideDrag, workspace: Workspace, also: @escaping (Bool) -> Void = { _ in }) -> T {
        lifted = Lifted(wide: wide, workspace: workspace, also: also)
        return payload
    }

    /// 只认本 App 拖起、带着 CuePad 自己类型的：选中的字拖过来也是本 App 的一场，不能当成上一次按住登记的那张卡。
    static func began(_ session: any UIDropSession) {
        guard let local = session.localDragSession, held?.session != ObjectIdentifier(local), let lifted,
              session.hasItemsConforming(toTypeIdentifiers: WideDrop.types.map(\.identifier)) else { return }
        ended()
        self.lifted = nil
        held = (ObjectIdentifier(local), lifted)
        lifted.workspace.dragging = lifted.wide
        lifted.also(true)
    }

    static func ended(_ session: any UIDropSession) {
        guard let local = session.localDragSession, held?.session == ObjectIdentifier(local) else { return }
        ended()
    }

    private static func ended() {
        guard let held else { return }
        self.held = nil
        held.lifted.workspace.dragging = .unknown
        held.lifted.also(false)
    }
}

/// 页里落点（`CardDrop`）所在托管视图上加的接收器：报拖的起止（`DragLift`），其余原样转给同一个视图上 SwiftUI 自己的接收器。
/// 同一个视图上有几个接收器时 UIKit 只问后加的这个（见 `WideColumnController.pageDrop`），所以要转。宽屏的块自己就是这样的接收器，那里不再加。
final class DropRelay: NSObject, UIDropInteractionDelegate {
    private final class Interaction: UIDropInteraction {
        let relay: DropRelay
        init(_ relay: DropRelay) {
            self.relay = relay
            super.init(delegate: relay)
        }
    }

    /// 从 `anchor` 往上找第一个挂着接收器的视图（SwiftUI 把页里的落点都挂在托管视图上）。SwiftUI 的接收器与落点同一轮建起，晚一圈再找。
    /// 宽屏主区的块里不装：块自己装（`WideColumnController.installDropTargets`），这里先装上的话 UIKit 问的就看先后，主区的落点时有时无（iPadOS 26 实测）。
    static func install(above anchor: UIView) {
        Task { @MainActor [weak anchor] in
            guard let anchor, !sequence(first: anchor as UIResponder, next: \.next).contains(where: { ($0 as? WideColumnController)?.pane == true }),
                  let host = sequence(first: anchor, next: \.superview).first(where: { $0.interactions.contains { $0 is UIDropInteraction } }),
                  !host.interactions.contains(where: { ($0 as? UIDropInteraction)?.delegate is DropRelay })
            else { return }
            host.addInteraction(Interaction(DropRelay()))
        }
    }

    private func sibling(of ours: UIDropInteraction) -> UIDropInteraction? {
        ours.view?.interactions.lazy.compactMap { $0 as? UIDropInteraction }.first { $0 !== ours && !($0.delegate is DropRelay) }
    }

    private func forward<R>(_ ours: UIDropInteraction, _ call: (any UIDropInteractionDelegate, UIDropInteraction) -> R) -> R? {
        guard let other = sibling(of: ours), let delegate = other.delegate else { return nil }
        return call(delegate, other)
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
        forward(interaction) { $0.dropInteraction?($1, canHandle: session) ?? true } ?? false
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnter session: any UIDropSession) {
        DragLift.began(session)
        forward(interaction) { $0.dropInteraction?($1, sessionDidEnter: session) }
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        DragLift.began(session)
        let proposal: UIDropProposal?? = forward(interaction) { $0.dropInteraction?($1, sessionDidUpdate: session) }
        return proposal.flatMap { $0 } ?? UIDropProposal(operation: .cancel)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession) {
        forward(interaction) { $0.dropInteraction?($1, sessionDidExit: session) }
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        forward(interaction) { $0.dropInteraction?($1, performDrop: session) }
    }

    /// 它没写这一条时 UIKit 用 `defaultPreview`；写了、交回 nil 是原地缩小淡掉。转的时候两样要分开。
    func dropInteraction(_ interaction: UIDropInteraction, previewForDropping item: UIDragItem, withDefault defaultPreview: UITargetedDragPreview) -> UITargetedDragPreview? {
        let previews = #selector(UIDropInteractionDelegate.dropInteraction(_:previewForDropping:withDefault:))
        return forward(interaction) { delegate, other in
            delegate.responds(to: previews) ? delegate.dropInteraction?(other, previewForDropping: item, withDefault: defaultPreview) : defaultPreview
        } ?? defaultPreview
    }

    func dropInteraction(_ interaction: UIDropInteraction, item: UIDragItem, willAnimateDropWith animator: any UIDragAnimating) {
        forward(interaction) { $0.dropInteraction?($1, item: item, willAnimateDropWith: animator) }
    }

    func dropInteraction(_ interaction: UIDropInteraction, concludeDrop session: any UIDropSession) {
        forward(interaction) { $0.dropInteraction?($1, concludeDrop: session) }
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession) {
        forward(interaction) { $0.dropInteraction?($1, sessionDidEnd: session) }
        DragLift.ended(session)
    }
}

/// 挂在页里放卡的那一层（`cardDragStage`）后面，替它在托管视图上装 `DropRelay`。
struct DropRelayAnchor: UIViewRepresentable {
    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ view: Anchor, context: Context) {}

    final class Anchor: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            isUserInteractionEnabled = false
            if window != nil { DropRelay.install(above: self) }
        }
    }
}
#endif
