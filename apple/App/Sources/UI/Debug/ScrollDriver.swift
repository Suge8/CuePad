#if os(iOS) && DEBUG
import UIKit

final class ScrollDriver: NSObject {
    private let scroll: UIScrollView
    private var link: CADisplayLink?
    private var direction: CGFloat
    private var left: (frames: Int, done: CheckedContinuation<Void, Never>)?

    init(_ scroll: UIScrollView, direction: CGFloat = 1) {
        self.scroll = scroll
        self.direction = direction
    }

    func run(frames: Int) async {
        await withCheckedContinuation { done in
            left = (frames, done)
            start()
        }
    }

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() { link?.invalidate() }

    @objc private func tick() {
        let maxY = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        var y = scroll.contentOffset.y + 40 * direction
        if y >= maxY { y = maxY; direction = -1 } else if y <= -scroll.adjustedContentInset.top { direction = 1 }
        scroll.contentOffset.y = y
        guard let left else { return }
        if left.frames > 1 {
            self.left = (left.frames - 1, left.done)
        } else {
            self.left = nil
            stop()
            left.done.resume()
        }
    }
}
#endif
