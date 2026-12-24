#if os(iOS)
import SwiftUI
import UIKit

struct PassageSelection: UIViewRepresentable {
    let passage: Passage
    let hand: PassageHand
    let copy: (String) -> Void
    let annotate: ((NSRange) -> Void)?
    let done: () -> Void

    func makeUIView(context: Context) -> PassageView {
        let view = PassageView(owner: self)
        view.environment = context.environment
        return view
    }

    func updateUIView(_ view: PassageView, context: Context) {
        view.owner = self
        view.environment = context.environment
    }
}

final class PassageView: UIView, UITextInput, UITextSelectionDisplayInteractionDelegate, UIGestureRecognizerDelegate {
    var owner: PassageSelection
    var environment = EnvironmentValues()
    private var bar: UIHostingController<AnyView>?
    private lazy var display = UITextSelectionDisplayInteraction(textInput: self, delegate: self)
    private var loupe: UITextLoupeSession?
    private var outside: UITapGestureRecognizer?
    /// 正拖着的手柄：另一头停在哪、手指离这一头多远
    private var drag: (fixed: Int, slip: CGVector)?
    private var again: PassageHand?
    var passage: Passage { owner.passage }
    var inputDelegate: UITextInputDelegate?
    lazy var tokenizer: UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
    var markedTextStyle: [NSAttributedString.Key: Any]?

    var selection = NSRange(location: 0, length: 0) {
        willSet { inputDelegate?.selectionWillChange(self) }
        didSet {
            inputDelegate?.selectionDidChange(self)
            display.isActivated = true
            display.setNeedsSelectionUpdate()
            hideBar()
        }
    }

    init(owner: PassageSelection) {
        self.owner = owner
        super.init(frame: .zero)
        // 落在手柄上当即就认，不等它动：等的话先被滚动接走
        let grab = UILongPressGestureRecognizer(target: self, action: #selector(grabbed))
        grab.minimumPressDuration = 0
        grab.delegate = self
        addGestureRecognizer(grab)
        // 选着时这一层盖着字，下面的收不到长按：在这里重新选
        let press = PassagePressRecognizer(target: self, action: #selector(pressed))
        press.delegate = self
        addGestureRecognizer(press)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFirstResponder: Bool { true }
    /// 只选字，不要键盘
    override var inputView: UIView? { UIView() }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { leave() }
        return resigned
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let outside { outside.view?.removeGestureRecognizer(outside) }
        outside = nil
        guard let window else { return hideBar() }
        addInteraction(display)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        window.addGestureRecognizer(tap)
        outside = tap
        owner.hand.attach(self)
    }

    /// 点在别的钮上，那颗钮照常生效，选区也撤
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { gestureRecognizer === outside }

    /// 选着时又长按：那一下是重新选，不当成点
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool { gestureRecognizer === outside && other is PassagePressRecognizer }

    /// 点选中的字收起或再出那一条，点别处就撤
    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        let point = tap.location(in: self)
        if let bar, bar.view.bounds.contains(tap.location(in: bar.view)) { return }
        guard handle(near: point) == nil else { return }
        guard passage.rects(in: selection).contains(where: { $0.contains(point) }) else { return leave() }
        if bar == nil { showBar() } else { hideBar() }
    }

    @objc private func pressed(_ press: PassagePressRecognizer) {
        let point = press.location(in: self)
        switch press.state {
        case .began:
            UISelectionFeedbackGenerator().selectionChanged()
            again = PassageHand(at: point)
            again?.attach(self)
        case .changed: again?.drag(to: point)
        default:
            again?.release()
            again = nil
        }
    }

    @objc private func grabbed(_ press: UILongPressGestureRecognizer) {
        let point = press.location(in: self)
        switch press.state {
        case .began:
            guard let handle = handle(near: point) else { return }
            drag = (handle.fixed, CGVector(dx: handle.at.x - point.x, dy: handle.at.y - point.y))
        case .changed:
            guard let drag else { return }
            let aim = CGPoint(x: point.x + drag.slip.dx, y: point.y + drag.slip.dy), index = passage.index(near: aim)
            if index != drag.fixed { selection = NSRange(location: min(index, drag.fixed), length: abs(index - drag.fixed)) }
            magnify(at: aim)
        default:
            drag = nil
            showBar()
        }
    }

    /// 离手指最近的那个手柄：它所在的那一行的中线上的点，与另一头停在哪
    private func handle(near point: CGPoint) -> (at: CGPoint, fixed: Int)? {
        let rects = passage.rects(in: selection)
        guard let first = rects.first, let last = rects.last else { return nil }
        let reach = ControlSize.target / 2, start = CGPoint(x: first.minX, y: first.minY), end = CGPoint(x: last.maxX, y: last.maxY)
        let toStart = hypot(point.x - start.x, point.y - start.y), toEnd = hypot(point.x - end.x, point.y - end.y)
        guard min(toStart, toEnd) < reach else { return nil }
        return toStart < toEnd ? (CGPoint(x: first.minX, y: first.midY), NSMaxRange(selection)) : (CGPoint(x: last.maxX, y: last.midY), selection.location)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { super.point(inside: point, with: event) || handle(near: point) != nil }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer is UILongPressGestureRecognizer else { return true }
        return (gestureRecognizer is PassagePressRecognizer) == (handle(near: gestureRecognizer.location(in: self)) == nil)
    }

    func magnify(at point: CGPoint) {
        guard let loupe else { return loupe = UITextLoupeSession.begin(at: point, fromSelectionWidgetView: nil, in: self) }
        loupe.move(to: point, withCaretRect: passage.caret(at: passage.index(near: point)), trackingCaret: true)
    }

    func leave() { owner.done() }

    func word(at point: CGPoint) -> NSRange {
        let near = PassagePosition(passage.character(at: point)?.location ?? passage.index(near: point))
        for direction in [UITextStorageDirection.forward, .backward] {
            if let word = tokenizer.rangeEnclosingPosition(near, with: .word, inDirection: .storage(direction)) as? PassageRange { return word.range }
        }
        return passage.character(at: point) ?? NSRange(location: near.index, length: 0)
    }

    /// 挂在滚动视图里，跟着字走，也不被后面的消息盖住。选区上面放不下就放下面
    func showBar() {
        loupe?.invalidate()
        loupe = nil
        hideBar()
        guard selection.length > 0 else { return leave() }
        guard let scroll = sequence(first: self as UIView, next: \.superview).lazy.compactMap({ $0 as? UIScrollView }).first else { return }
        let owner = owner, range = selection, quote = passage.text.substring(with: range)
        let bar = UIHostingController(rootView: AnyView(PassageBar(
            copy: {
                owner.copy(quote)
                owner.done()
            },
            annotate: owner.annotate.map { annotate in
                {
                    annotate(range)
                    owner.done()
                }
            }).environment(\.self, environment)))
        bar.safeAreaRegions = []
        bar.view.backgroundColor = .clear
        let size = bar.sizeThatFits(in: scroll.bounds.size), gap = Spacing.block
        let picked = convert(passage.rects(in: range).reduce(.null) { $0.union($1) }, to: scroll)
        let seen = scroll.bounds.inset(by: scroll.adjustedContentInset).insetBy(dx: Spacing.page, dy: Spacing.item)
        let above = picked.minY - gap - size.height, below = picked.maxY + gap
        let y = above >= seen.minY ? above : min(below, seen.maxY - size.height)
        bar.view.frame = CGRect(origin: CGPoint(x: max(seen.minX, min(picked.midX - size.width / 2, seen.maxX - size.width)), y: y), size: size)
        bar.view.alpha = 0
        scroll.addSubview(bar.view)
        Motion.Fade.animate { bar.view.alpha = 1 }
        // SwiftUI 的滚动视图只向读屏报自己的内容，外加的子视图由这里报
        accessibilityElements = [bar.view!]
        self.bar = bar
    }

    private func hideBar() {
        bar?.view.removeFromSuperview()
        bar = nil
        accessibilityElements = nil
    }
}
#endif
