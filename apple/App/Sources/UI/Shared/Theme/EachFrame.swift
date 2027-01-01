import SwiftUI

/// 每一帧照这一帧上屏的时刻（`Date` 的参考时刻起算）重画一遍，`paused` 时停在最后画的那一刻。
/// 同 `TimelineView(.animation)`，只是明着要高刷屏的 120 帧（`Motion.Glide.frames`）：那边走多少帧系统没有写明，整屏的字跟着它往上走时，60 帧看得出一格一格。
/// 里面的换了也等下一帧一起换上：当场换的话，来一截字的那一帧里整栏排两遍，晚一帧。
struct EachFrame<Content: View>: View {
    let paused: Bool
    @ViewBuilder let content: (_ t: Double) -> Content
    @State private var drawn: (t: Double, content: (Double) -> Content)?

    var body: some View {
        let (t, content) = (paused ? nil : drawn) ?? (Date.now.timeIntervalSinceReferenceDate, content)
        content(t).background(alignment: .topLeading) {
            if !paused {
                FrameBeat { drawn = ($0, self.content) }.frame(width: 1, height: 1).readerHidden(true)
                    .onAppear { drawn = (t, content) }
                    .onDisappear { drawn = nil }
            }
        }
    }
}

private struct FrameBeat {
    let beat: (Double) -> Void

    final class Heart: PlatformView {
        var beat: (Double) -> Void = { _ in }
        private var frames: FrameLink?

        isolated deinit { frames?.stop() }

        private func follow() {
            frames?.stop()
            frames = window == nil ? nil : FrameLink(on: self) { [weak self] in self?.beat(Date.now.timeIntervalSinceReferenceDate + $0 - CACurrentMediaTime()) }
        }

        #if os(iOS)
        override func didMoveToWindow() {
            super.didMoveToWindow()
            follow()
        }
        #else
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            follow()
        }
        #endif
    }
}

#if os(iOS)
extension FrameBeat: UIViewRepresentable {
    func makeUIView(context: Context) -> Heart { Heart() }
    func updateUIView(_ heart: Heart, context: Context) { heart.beat = beat }
}
#else
extension FrameBeat: NSViewRepresentable {
    func makeNSView(context: Context) -> Heart { Heart() }
    func updateNSView(_ heart: Heart, context: Context) { heart.beat = beat }
}
#endif

/// 每一帧叫一声，给的是这一帧上屏的时刻；`stop` 之前一直叫。
final class FrameLink: NSObject {
    private var link: CADisplayLink!
    private let run: (CFTimeInterval) -> Void

    init(on view: PlatformView, _ run: @escaping (CFTimeInterval) -> Void) {
        self.run = run
        super.init()
        #if os(iOS)
        link = CADisplayLink(target: self, selector: #selector(fire))
        #else
        link = view.displayLink(target: self, selector: #selector(fire))
        #endif
        link.preferredFrameRateRange = Motion.Glide.frames
        link.add(to: .main, forMode: .common)
    }

    func stop() { link.invalidate() }

    @objc private func fire(_ link: CADisplayLink) { run(link.targetTimestamp) }
}
