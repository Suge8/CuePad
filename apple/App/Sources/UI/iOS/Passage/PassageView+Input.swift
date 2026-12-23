#if os(iOS)
import UIKit

extension PassageView {
    var selectedTextRange: UITextRange? {
        get { PassageRange(selection) }
        set {
            guard let range = (newValue as? PassageRange)?.range, range.length > 0 else { return leave() }
            selection = range
        }
    }

    var beginningOfDocument: UITextPosition { PassagePosition(0) }
    var endOfDocument: UITextPosition { PassagePosition(passage.text.length) }

    func text(in range: UITextRange) -> String? { (range as? PassageRange).map { passage.text.substring(with: $0.range) } }

    func textRange(from start: UITextPosition, to end: UITextPosition) -> UITextRange? {
        let (a, b) = (start.index, end.index)
        return PassageRange(NSRange(location: min(a, b), length: abs(b - a)))
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        let at = position.index + offset
        return 0...passage.text.length ~= at ? PassagePosition(at) : nil
    }

    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        switch direction {
        case .left: return self.position(from: position, offset: -offset)
        case .up, .down:
            let caret = passage.caret(at: position.index), step = CGFloat(offset) * caret.height * (direction == .up ? -1 : 1)
            return PassagePosition(passage.index(near: CGPoint(x: caret.midX, y: caret.midY + step)))
        default: return self.position(from: position, offset: offset)
        }
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        position.index == other.index ? .orderedSame : position.index < other.index ? .orderedAscending : .orderedDescending
    }

    func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int { toPosition.index - from.index }

    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        direction == .left || direction == .up ? range.start : range.end
    }

    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        direction == .left || direction == .up ? textRange(from: beginningOfDocument, to: position) : textRange(from: position, to: endOfDocument)
    }

    func firstRect(for range: UITextRange) -> CGRect { (range as? PassageRange).flatMap { passage.rects(in: $0.range).first } ?? .zero }
    func caretRect(for position: UITextPosition) -> CGRect { passage.caret(at: position.index) }

    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        guard let range = (range as? PassageRange)?.range else { return [] }
        let rects = passage.rects(in: range)
        return rects.enumerated().map { PassageRect($1, first: $0 == 0, last: $0 == rects.count - 1) }
    }

    func closestPosition(to point: CGPoint) -> UITextPosition? { PassagePosition(passage.index(near: point)) }

    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
        PassagePosition(min(max(passage.index(near: point), range.start.index), range.end.index))
    }

    func characterRange(at point: CGPoint) -> UITextRange? { passage.character(at: point).map(PassageRange.init) }

    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection { .natural }

    // MARK: 只读：协议要、用不上

    var markedTextRange: UITextRange? { nil }
    var hasText: Bool { true }
    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {}
    func unmarkText() {}
    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}
    func replace(_ range: UITextRange, withText text: String) {}
    func insertText(_ text: String) {}
    func deleteBackward() {}
}

final class PassagePosition: UITextPosition {
    let place: Int
    init(_ place: Int) { self.place = place }
}

extension UITextPosition {
    var index: Int { (self as? PassagePosition)?.place ?? 0 }
}

final class PassageRange: UITextRange {
    let range: NSRange
    init(_ range: NSRange) { self.range = range }
    override var start: UITextPosition { PassagePosition(range.location) }
    override var end: UITextPosition { PassagePosition(NSMaxRange(range)) }
    override var isEmpty: Bool { range.length == 0 }
}

private final class PassageRect: UITextSelectionRect {
    private let box: CGRect, first: Bool, last: Bool
    init(_ box: CGRect, first: Bool, last: Bool) { (self.box, self.first, self.last) = (box, first, last) }
    override var rect: CGRect { box }
    override var writingDirection: NSWritingDirection { .natural }
    override var containsStart: Bool { first }
    override var containsEnd: Bool { last }
    override var isVertical: Bool { false }
}
#endif
