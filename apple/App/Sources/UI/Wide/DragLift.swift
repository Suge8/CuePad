#if os(iOS)
import SwiftUI

/// 触屏上拖的是谁、何时起止。SwiftUI 在 iOS 只从 27 起报拖的起止（`onDragSessionUpdated`），落点自己只收得到拖进拖出与放下：拖到别处放下或取消时它收不到。
/// 拖的是谁挂在拖着的那个东西身上（`provider`）；起止由 UIKit 的落点接收器报：拖进它算开始，
/// 拖结束时 UIKit 对每个见过这一场的接收器都报一次结束（UIDropInteraction.h 的 `sessionDidEnd`），放在哪、取消都收得到。
/// 接收器是宽屏的块（`WideColumnController`）与页里落点所在托管视图上的 `DropRelay`。
enum DragLift {
    private final class Lifted {
        let wide: WideDrag
        let workspace: Workspace
        let also: (Bool) -> Void

        init(wide: WideDrag, workspace: Workspace, also: @escaping (Bool) -> Void) {
            (self.wide, self.workspace, self.also) = (wide, workspace, also)
        }
    }

    private static let lifts = NSMapTable<NSItemProvider, Lifted>.weakToStrongObjects()
    private static var held: (session: any UIDragSession, lifted: Lifted)?

    /// 拖这一块时交给系统的东西，带着它是谁。不能在系统来取的那一刻记下"正在拖的是它"：SwiftUI 只在第一次拖起时来取（`.draggable` 与 `.onDrag` 都是，iOS 27 实测），
    /// 之后一直用手上那份，拖了没放成、再拖同一张就没人记，哪里都放不下。
    static func provider(as wide: WideDrag, workspace: Workspace, also: @escaping (Bool) -> Void = { _ in }) -> NSItemProvider {
        let provider = NSItemProvider()
        lifts.setObject(Lifted(wide: wide, workspace: workspace, also: also), forKey: provider)
        return provider
    }

    static func provider(_ payload: some Transferable & Sendable, as wide: WideDrag, workspace: Workspace, also: @escaping (Bool) -> Void = { _ in }) -> NSItemProvider {
        let provider = provider(as: wide, workspace: workspace, also: also)
        provider.register(payload)
        return provider
    }

    static func began(_ session: any UIDropSession) {
        guard let local = session.localDragSession, held?.session !== local,
              let lifted = local.items.lazy.compactMap({ lifts.object(forKey: $0.itemProvider) }).first else { return }
        ended()
        held = (local, lifted)
        lifted.workspace.dragging = lifted.wide
        lifted.also(true)
    }

    static func ended(_ session: any UIDropSession) {
        guard let local = session.localDragSession, held?.session === local else { return }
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

    /// 从 `anchor` 往上找第一个挂着接收器的视图（SwiftUI 把页里的落点都挂在托管视图上）。拖起的那一刻装，落点都已建好；SwiftUI 后来又加过接收器的，挪回最后。
    /// 宽屏主区的块里不装：块自己装（`WideColumnController.installDropTargets`），这里先装上的话 UIKit 问的就看先后，主区的落点时有时无（iPadOS 26 实测）。
    static func install(above anchor: UIView) {
        guard !sequence(first: anchor as UIResponder, next: \.next).contains(where: { ($0 as? WideColumnController)?.pane == true }),
              let host = sequence(first: anchor, next: \.superview).first(where: { $0.interactions.contains { $0 is UIDropInteraction } })
        else { return }
        let drops = host.interactions.compactMap { $0 as? UIDropInteraction }
        guard !(drops.last is Interaction) else { return }
        drops.filter { $0 is Interaction }.forEach(host.removeInteraction)
        host.addInteraction(Interaction(DropRelay()))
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

/// 挂在页里放卡的那一层（`cardDragStage`）后面：拖起时从它往上找托管视图，装 `DropRelay`。
struct DropRelayAnchor: UIViewRepresentable {
    let drags: CardDrags

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        drags.anchor = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}
#endif
