import CueStore
import CueText
import SwiftUI

/// 这一轮先前的回复与子代理交回收成的一行（`Chat.traced`）：几段回复、几次交回，后面是收着的最近一段的头一句。
/// 点开一条一行，回复再点开才是全文：长跑的一轮里能收着上百条（真实库里最多 95 段回复），全文一次排开主线程要卡住。
struct TraceLine<Row: View>: View {
    let id: UUID
    let earlier: [ChatEntry]
    @ViewBuilder let row: (ChatEntry) -> Row
    @Environment(\.palette) private var palette
    @Environment(\.roundFolds) private var folds

    var body: some View {
        let open = folds!.open([id.uuidString])
        let replies = earlier.filter { $0.role == .pi }, returns = earlier.count { $0.role == .machine }
        Fold(open: open) {
            NoteLine(icon: .earlier, open: open.wrappedValue) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    count(replies.count, .said)
                    if returns > 0 { count(returns, .relay) }
                    if !open.wrappedValue { Text(verbatim: replies.last!.gist).lineLimit(1).foregroundStyle(palette.ink3).transition(.opacity) }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Dotted(String(localized: "先前 \(replies.count) 段回复"), returns > 0 ? String(localized: "\(returns) 次交回") : nil).spoken)
        } content: {
            if open.wrappedValue {
                NoteThread {
                    ForEach(earlier) { entry in
                        if entry.role == .pi { TraceReply(entry: entry, open: folds!.open(["reply/\(entry.id)"])) { row(entry) } } else { row(entry) }
                    }
                }
            }
        }
    }

    private func count(_ count: Int, _ icon: Icon) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.hair) {
            Image(icon).font(Typography.caption2)
            Text(verbatim: "\(count)")
        }
        .fixedSize()
    }
}

private struct TraceReply<Full: View>: View {
    let entry: ChatEntry
    @Binding var open: Bool
    @ViewBuilder let full: Full

    var body: some View {
        Fold(open: $open) {
            NoteLine(icon: .said, open: open) { Text(verbatim: entry.gist).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
        } content: {
            if open { full.padding(.vertical, Spacing.item) }
        }
    }
}

private extension ChatEntry {
    var gist: String { MarkdownBlock.firstSentence(text) ?? "" }
}
