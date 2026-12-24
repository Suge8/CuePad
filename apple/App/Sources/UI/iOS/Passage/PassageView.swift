#if os(iOS)
import SwiftUI
import UIKit

struct PassageSelection: UIViewRepresentable {
    let passage: Passage
    let hand: PassageHand
    let done: () -> Void

    func makeUIView(context: Context) -> PassageView { PassageView(owner: self) }

    func updateUIView(_ view: PassageView, context: Context) { view.owner = self }
}

final class PassageView: UIView, UITextInput, UITextSelectionDisplayInteractionDelegate, UIGestureRecognizerDelegate {
    private static weak var current: PassageView?
    var owner: PassageSelection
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
            if owner.hand.offered != nil { owner.hand.offered = nil }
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

    /// 同时只有一处选着，别处的撤掉。不靠抢键盘焦点（`becomeFirstResponder`）：iPad 接着键盘时会在底下冒出一条空的输入工具条，把整页顶上去
    func takeOver() {
        if Self.current !== self { Self.current?.leave() }
        Self.current = self
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let outside { outside.view?.removeGestureRecognizer(outside) }
        outside = nil
        guard let window else { return }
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
        guard handle(near: point) == nil else { return }
        guard passage.rects(in: selection).contains(where: { $0.contains(point) }) else { return leave() }
        if owner.hand.offered == nil { offer() } else { owner.hand.offered = nil }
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
            offer()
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

    /// 选好了：旁边出那一条
    func offer() {
        loupe?.invalidate()
        loupe = nil
        guard selection.length > 0 else { return leave() }
        owner.hand.offered = selection
    }
}
#endif
