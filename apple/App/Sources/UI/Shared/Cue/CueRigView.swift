import QuartzCore
import SwiftUI

/// 一只 `CueRig` 挂在一个 NSView / UIView 的层上，填满给它的方框。换拍走 `CueRig.show`；待机开不开（`idle`）由调用方按 `LoopsPlay` 给。
/// lively：头像够大，看得清第二、三档（偶发的小动作、对事的反应）；stir：那几件事各自最近一次的时刻，变了就反应一下。
struct CueRigView {
    let beat: CueBeat
    let sheet: CGImage
    let idle: Bool
    let reduced: Bool
    let lively: Bool
    let stir: CueMoments?

    final class Host: LoopHostBase {
        private var rig: CueRig?
        private var idling: CueBeat?
        private var stirred: CueMoments?

        #if os(iOS)
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            fit()
        }
        #else
        override init(frame: CGRect) {
            super.init(frame: frame)
            wantsLayer = true
        }

        /// 层的坐标与 iOS 一样 y 朝下（`contents` 的位图不随之颠倒）
        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            fit()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        #endif

        required init?(coder: NSCoder) { fatalError() }

        func show(_ view: CueRigView) {
            let rig = rig ?? {
                let rig = CueRig(beat: view.beat, sheet: view.sheet)
                hostLayer.addSublayer(rig.root)
                self.rig = rig
                fit()
                return rig
            }()
            rig.stirring = view.idle && !view.reduced && view.lively
            // 先反应再换拍：发出一句同时换了拍的话，那一扑先定下不眨的那段，换拍那一眨排到扑完
            react(view.stir, rig)
            rig.show(view.beat, reduced: view.reduced)
            let wanted = view.idle && !view.reduced ? view.beat : nil
            if wanted != idling {
                idling = wanted
                rig.idle(wanted)
            }
        }

        /// 只对刚发生的反应（头像后来才出现、或停着时发生的不补）；从事情发生那一刻起，同屏几只同步
        private func react(_ stir: CueMoments?, _ rig: CueRig) {
            defer { stirred = stir }
            guard let stir, let stirred, stir != stirred else { return }
            let now = Date.now, media = CACurrentMediaTime()
            for event in CueRig.Stir.allCases {
                guard let at = stir[event], at != stirred[event], now.timeIntervalSince(at) < 1 else { continue }
                rig.stir(event, at: media - now.timeIntervalSince(at))
            }
        }

        private func fit() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rig?.layout(side: min(bounds.width, bounds.height))
            CATransaction.commit()
        }

        #if os(iOS)
        private var hostLayer: CALayer { layer }
        #else
        private var hostLayer: CALayer { layer! }
        #endif
    }
}

#if os(iOS)
extension CueRigView: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(frame: .zero) }
    func updateUIView(_ host: Host, context: Context) { host.show(self) }
}
#else
extension CueRigView: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(frame: .zero) }
    func updateNSView(_ host: Host, context: Context) { host.show(self) }
}
#endif
