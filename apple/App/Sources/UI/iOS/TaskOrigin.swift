#if os(iOS)
import SwiftUI
import UIKit

extension View {
    /// 手机上点这一处开的任务纸从它长出、点外面收起时收回它（`SheetOrigin`）。
    func taskOrigin(_ id: UUID) -> some View { background { TaskOrigin(id: id) } }
}

/// 挂在行底下、不接点按的一块平台视图：开的那一刻按手指落点认出是哪一行，收起时直接问它此刻在窗口里的框，滚动时不用每帧记。
/// 不在眼前的格、推走的页、懒加载撤掉的行都从窗口上摘下，问到的就是没有。
struct TaskOrigin: UIViewRepresentable {
    let id: UUID

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ probe: Probe, context: Context) { probe.id = id }

    static func pressed(_ id: UUID, at point: CGPoint?) -> SheetOrigin? {
        guard let point, let probe = Probe.shown.allObjects.first(where: { $0.id == id && $0.onScreen?.contains(point) == true }),
            let frame = probe.onScreen
        else { return nil }
        return SheetOrigin(from: frame) { [weak probe] in probe?.onScreen }
    }

    final class Probe: UIView {
        static let shown = NSHashTable<Probe>.weakObjects()
        var id: UUID?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { Self.shown.remove(self) } else { Self.shown.add(self) }
        }

        var onScreen: CGRect? {
            guard let window else { return nil }
            let frame = convert(bounds, to: nil)
            return frame.intersects(window.bounds) ? frame : nil
        }
    }
}
#endif
