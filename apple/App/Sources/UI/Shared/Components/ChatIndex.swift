import CueText
import SwiftUI

struct ChatIndex: View {
    let marks: [ChatMark]
    let ids: [UUID]
    let reading: ChatReading
    let scrolling: Bool
    let crowded: Bool
    let jump: (UUID) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.chatBottomInset) private var bottomInset
    @Environment(\.skyPage) private var skyPage
    @ScaledMetric(relativeTo: .body) private var row: CGFloat = 32
    @State private var lingering = false
    @State private var open = false
    @State private var keyboard = false

    private static let width: CGFloat = 16
    private static let dash: CGFloat = 8
    private static let dot: CGFloat = 5
    private static let pitch: CGFloat = 10
    private static let visibleMarks = 30
    private static let restOpacity = 0.35
    static let room: CGFloat = Spacing.tight + width + Spacing.item
    private static let linger: Duration = .milliseconds(2500)

    /// 页底是天时同挤着时一样，停着不显、滚起来才出来：天是花的，停着时淡的那几档记号读不出，只剩此刻那一条亮着，
    /// 像落在页边的一道划痕（被当成画坏了的一条小横杠）。
    private var shown: Bool { !keyboard && (!(crowded || skyPage) || scrolling || lingering || open) }

    var body: some View {
        EdgeIndex(
            groups: [marks], edge: .trailing, metrics: .init(width: Self.width, pitch: Self.pitch, tall: row, short: row, panel: 320),
            shut: .marks(Self.visibleMarks), current: current,
            label: "对话目录", spoken: { ($0.preview, "") }, choose: { jump($0.id) }, expandedChanged: { open = $0 },
            mark: mark, words: words, overflow: { _ in EmptyView() })
            .padding(.top, FloatingGlyph.clearance)
            .padding(.bottom, bottomInset + FloatingGlyph.clearance)
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(shown)
            .readerHidden(keyboard)
            .animation(Motion.spatial(Motion.fade, reduceMotion: reduceMotion), value: shown)
            .task(id: scrolling || open) {
                guard !scrolling, !open else { lingering = true; return }
                guard (try? await Task.sleep(for: Self.linger)) != nil else { return }
                lingering = false
            }
            #if os(iOS)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboard = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboard = false }
            #endif
    }

    private var current: UUID? {
        guard let at = reading.id else { return nil }
        let said = Set(marks.map(\.id))
        var last: UUID?
        for id in ids {
            if said.contains(id) { last = id }
            if id == at { return last }
        }
        return nil
    }

    private func mark(_ mark: ChatMark, _ cell: EdgeIndexCell) -> some View {
        Mark(kind: mark.kind, current: cell.current, lit: cell.current || cell.expanded || scrolling || lingering)
    }

    /// 墨在这里取，不用外面那一层的：收着时压在 Cue 的天上，记号照天上的那一套（`EdgeIndex` 给换的）。
    private struct Mark: View {
        let kind: ChatMark.Kind
        let current: Bool
        let lit: Bool
        @Environment(\.palette) private var palette

        var body: some View {
            Group {
                if kind == .boundary {
                    Circle().frame(width: ChatIndex.dot, height: ChatIndex.dot)
                } else {
                    Capsule().frame(width: ChatIndex.dash, height: current ? 2.5 : 1.5)
                }
            }
            .foregroundStyle(current ? palette.ink : kind == .boundary ? palette.ink2 : palette.ink3)
            .opacity(lit ? 1 : ChatIndex.restOpacity)
        }
    }

    private func words(_ mark: ChatMark, _ cell: EdgeIndexCell) -> some View {
        HStack(spacing: Spacing.glyph) {
            if mark.kind == .boundary { Image(.renew).font(Glyph.mark) }
            Text(verbatim: mark.preview).lineLimit(1).truncationMode(.tail)
        }
        .font(Typography.secondary)
        .foregroundStyle(mark.kind == .boundary ? palette.ink2 : palette.ink)
        .padding(.trailing, Spacing.tight)
    }
}

@Observable final class ChatReading {
    var id: UUID?
}

nonisolated struct ChatMark: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case said, boundary }

    let id: UUID
    let kind: Kind
    let preview: String

    static func of(_ entries: [ChatEntry]) -> [ChatMark] {
        enough(entries.compactMap { entry in
            switch entry.role {
            case .user, .answer, .outgoing: ChatMark(id: entry.id, kind: .said, preview: firstLine(entry.text))
            case .notice(let notice) where notice.changesContext: ChatMark(id: entry.id, kind: .boundary, preview: notice.label)
            case .notice, .pi, .machine, .preview, .trace: nil
            }
        })
    }

    static func enough(_ marks: [ChatMark]) -> [ChatMark] { marks.count < 2 ? [] : marks }

    static func firstLine(_ stored: String) -> String {
        if let line = CueFormat.plainText(stored).split(whereSeparator: \.isNewline).first { return line.trimmingCharacters(in: .whitespaces) }
        let images = CueFormat.parse(stored).count { if case .image = $0 { true } else { false } }
        return images > 0 ? String(localized: "\(images) 张图片") : ""
    }
}

extension EnvironmentValues {
    @Entry var chatReading: ChatReading?
}
