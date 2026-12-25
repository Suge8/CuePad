import SwiftUI
#if os(iOS)
import CueStore
import UIKit
#endif

extension View {
    /// 一条回答里的一段正文（第几段，同 `MarkdownText.proseTexts`）：iOS 上长按选字，旁边一条是复制与批注。Mac 上 `Text` 自己可选（`selectable`）。
    @ViewBuilder func picksPassage(_ text: AttributedString, run: Int) -> some View {
        #if os(iOS)
        modifier(PassagePick(text: text, run: run))
        #else
        self
        #endif
    }
}

#if os(iOS)
extension EnvironmentValues {
    /// 里面的正文能长按选字的那条回答（Cue 的回答也是）
    @Entry var passageEntry: UUID?
    /// 给选中的一段写批注；没有它（Cue 的回答）只有复制
    @Entry var annotate: Annotate?
}

struct Annotate: Equatable {
    let session: UUID
    let note: (ReplyNote) -> Void

    nonisolated static func == (a: Self, b: Self) -> Bool { a.session == b.session }
}

private struct PassagePick: ViewModifier {
    let text: AttributedString
    let run: Int
    @Environment(\.passageEntry) private var entry

    @ViewBuilder func body(content: Content) -> some View {
        if let entry { content.modifier(Picking(text: text, run: run, entry: entry)) } else { content }
    }
}

/// 系统给 `Text` 的选字（`textSelection`）不能用：iOS 26 上只有整段拷贝，27 上跨不了段，两版都不让往菜单里加"批注"、也读不到选区。
/// 所以字还是 `Text` 画，按住时才在上面盖一块不画字的 `PassageView`，字的位置取 `Text` 自己排好的（`Text.LayoutKey`），系统的选区、手柄与放大镜架在它上面，那一条是 `PassageBar`，
/// 选完就撤。否决的：盖一个字透明的 `UITextView`——`Text` 折行时整段权衡断点，与 TextKit 折在不同的字上，选区对不上看见的字。
private struct Picking: ViewModifier {
    let text: AttributedString
    let run: Int
    let entry: UUID
    @State private var hand: PassageHand?
    @Environment(\.annotate) private var annotate
    @Environment(\.palette) private var palette
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        LaidAlike {
            content
            if let hand { selection(over: content, by: hand) }
        }
        .contentShape(.rect)
        .gesture(PassagePress { hand = $0 })
        .accessibilityActions {
            Button("复制") { workspace.copy(string as String) }
            if let annotate { Button("批注") { annotate.note(note(NSRange(location: 0, length: string.length))) } }
        }
        .onChange(of: text) { hand = nil }
    }

    /// 字的位置从按住时另排的这一份上读，它不画。位置按窗口记、滚动时每帧都变：直接读看得见的那份，没按住时屏上每条回答也每帧重报一遍。
    private func selection(over content: Content, by hand: PassageHand) -> some View {
        content.hidden()
            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                GeometryReader { proxy in
                    let passage = Passage(text, layouts.map { ($0.layout, proxy[$0.origin]) })
                    PassageSelection(passage: passage, hand: hand) { leave(hand) }
                        .anchorPreference(key: PassageOffer.Key.self, value: .rect(hand.offered.map(passage.bounds) ?? .zero)) { picked in
                            hand.offered.map { offer($0, at: picked, hand) }
                        }
                }
            }
            .tint(palette.signature)
    }

    private func leave(_ hand: PassageHand) { if self.hand === hand { self.hand = nil } }

    private func offer(_ range: NSRange, at picked: Anchor<CGRect>, _ hand: PassageHand) -> PassageOffer {
        PassageOffer(
            picked: picked,
            copy: {
                workspace.copy(string.substring(with: range))
                leave(hand)
            },
            annotate: annotate.map { annotate in
                {
                    annotate.note(note(range))
                    leave(hand)
                }
            })
    }

    private var string: NSString { String(text.characters) as NSString }

    private func note(_ range: NSRange) -> ReplyNote {
        ReplyNote(entry: entry, run: run, location: range.location, quote: string.substring(with: range))
    }
}

/// 从按下到撤掉的这一次选字：选中按着的词，不松手接着拖就往外选，松手出那一条。选区与那一条出没出只记在这里，`PassageView` 照着画
@Observable final class PassageHand {
    var selection = NSRange(location: 0, length: 0)
    /// 松着手、等着挑一项
    var settled = false
    @ObservationIgnored private var start: CGPoint
    @ObservationIgnored private weak var view: PassageView?
    @ObservationIgnored private var anchor = NSRange(location: 0, length: 0)

    init(at start: CGPoint) { self.start = start }

    var offered: NSRange? { settled && selection.length > 0 ? selection : nil }

    func attach(_ view: PassageView) {
        self.view = view
        if selection.length == 0 { selectWord(in: view) }
    }

    /// 选着时又长按别处：从那里重新选
    func press(at point: CGPoint) {
        start = point
        settled = false
        if let view { selectWord(in: view) }
    }

    func drag(to point: CGPoint) {
        guard let view else { return }
        selection = NSUnionRange(anchor, view.word(at: point))
        view.magnify(at: point)
    }

    func release() {
        settled = true
        view?.released()
    }

    private func selectWord(in view: PassageView) {
        anchor = view.word(at: start)
        selection = anchor
    }
}

final class PassagePressRecognizer: UILongPressGestureRecognizer {}

private struct PassagePress: UIGestureRecognizerRepresentable {
    let began: (PassageHand) -> Void

    final class Coordinator { var hand: PassageHand? }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> PassagePressRecognizer { PassagePressRecognizer() }

    func handleUIGestureRecognizerAction(_ recognizer: PassagePressRecognizer, context: Context) {
        let point = context.converter.localLocation
        switch recognizer.state {
        case .began:
            let hand = PassageHand(at: point)
            context.coordinator.hand = hand
            UISelectionFeedbackGenerator().selectionChanged()
            began(hand)
        case .changed: context.coordinator.hand?.drag(to: point)
        case .ended, .cancelled, .failed:
            context.coordinator.hand?.release()
            context.coordinator.hand = nil
        default: break
        }
    }
}
#endif
