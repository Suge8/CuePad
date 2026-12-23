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
        view.appeared = { [hand] in hand.attach($0) }
        return view
    }

    func updateUIView(_ view: PassageView, context: Context) { view.owner = self }
}

final class PassageView: UIView, UITextInput, UIEditMenuInteractionDelegate, UITextSelectionDisplayInteractionDelegate, UIGestureRecognizerDelegate {
    var owner: PassageSelection
    var appeared: (PassageView) -> Void = { _ in }
    private lazy var menu = UIEditMenuInteraction(delegate: self)
    private lazy var display = UITextSelectionDisplayInteraction(textInput: self, delegate: self)
    private var loupe: UITextLoupeSession?
    private var outside: UITapGestureRecognizer?
    /// 正拖着的手柄：另一头停在哪、手指离这一头多远
    private var drag: (fixed: Int, slip: CGVector)?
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
        }
    }

    init(owner: PassageSelection) {
        self.owner = owner
        super.init(frame: .zero)
        addInteraction(menu)
        // 落在手柄上当即就认，不等它动：等的话先被滚动接走
        let grab = UILongPressGestureRecognizer(target: self, action: #selector(grabbed))
        grab.minimumPressDuration = 0
        grab.delegate = self
        addGestureRecognizer(grab)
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
        guard let window else { return }
        addInteraction(display)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        window.addGestureRecognizer(tap)
        outside = tap
        appeared(self)
    }

    /// 点在别的钮上，那颗钮照常生效，选区也撤
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { gestureRecognizer === outside }

    /// 点选中的字再出菜单，点别处就撤
    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        let point = tap.location(in: self)
        guard handle(near: point) == nil else { return }
        if passage.rects(in: selection).contains(where: { $0.contains(point) }) { presentMenu() } else { leave() }
    }

    @objc private func grabbed(_ press: UILongPressGestureRecognizer) {
        let point = press.location(in: self)
        switch press.state {
        case .began:
            guard let handle = handle(near: point) else { return }
            drag = (handle.fixed, CGVector(dx: handle.at.x - point.x, dy: handle.at.y - point.y))
            menu.dismissMenu()
        case .changed:
            guard let drag else { return }
            let aim = CGPoint(x: point.x + drag.slip.dx, y: point.y + drag.slip.dy), index = passage.index(near: aim)
            if index != drag.fixed { selection = NSRange(location: min(index, drag.fixed), length: abs(index - drag.fixed)) }
            magnify(at: aim)
        default:
            drag = nil
            presentMenu()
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
        gestureRecognizer is UILongPressGestureRecognizer ? handle(near: gestureRecognizer.location(in: self)) != nil : true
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

    func presentMenu() {
        loupe?.invalidate()
        loupe = nil
        guard selection.length > 0 else { return leave() }
        let rect = firstRect(for: PassageRange(selection))
        menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: CGPoint(x: rect.midX, y: rect.midY)))
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]) -> UIMenu? { actions(selection) }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        passage.rects(in: selection).reduce(.null) { $0.union($1) }
    }

    private func actions(_ range: NSRange) -> UIMenu {
        let owner = owner, quote = passage.text.substring(with: range)
        let copy = UIAction(title: String(localized: "复制", table: "Menu"), image: Icon.copy.platformImage) { _ in
            owner.copy(quote)
            owner.done()
        }
        let annotate = owner.annotate.map { annotate in
            UIAction(title: String(localized: "批注", table: "Menu"), image: Icon.annotate.platformImage) { _ in
                annotate(range)
                owner.done()
            }
        }
        return UIMenu(children: [copy, annotate].compactMap(\.self))
    }
}
#endif
