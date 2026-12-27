import CueStore
import CueText
import SwiftUI

/// 这一轮先前的回复与子代理交回收成的一行（`Chat.traced`），写着里面有几段回复、几次交回。
/// 点开一条一行，回复再点开才是全文：长跑的一轮里能收着上百条（真实库里最多 95 段回复），全文一次排开主线程要卡住。
struct TraceLine<Row: View>: View {
    let id: UUID
    let earlier: [ChatEntry]
    @ViewBuilder let row: (ChatEntry) -> Row

    var body: some View {
        let replies = earlier.count { $0.role == .pi }, returns = earlier.count { $0.role == .machine }
        FoldedReplies(
            key: "earlier/\(id)", title: Dotted(String(localized: "先前 \(replies) 段回复"), returns > 0 ? String(localized: "子代理交回 \(returns) 次") : nil)
        ) {
            ForEach(earlier) { entry in
                if entry.role == .pi { FoldedReply(reply: entry, title: MarkdownBlock.firstSentence(entry.text) ?? "") { row(entry) } } else { row(entry) }
            }
        }
    }
}

/// 同一份回答先前写过的几稿（`ChatEntry.versions`），收成挨着正文的一行。这里只有字，写它们的那些步骤在正文的过程里（`RoundProcess.earlier`）。
struct VersionsLine: View {
    let id: UUID
    let versions: [ChatEntry]
    let session: MessageSession

    var body: some View {
        FoldedReplies(key: "versions/\(id)", title: Dotted(String(localized: "先前 \(versions.count) 稿"))) {
            if versions.count == 1 {
                text(versions[0]).padding(.vertical, Spacing.item)
            } else {
                ForEach(Array(versions.enumerated()), id: \.element.id) { index, version in
                    FoldedReply(reply: version, title: String(localized: "第 \(index + 1) 稿")) { text(version) }
                }
            }
        }
    }

    private func text(_ version: ChatEntry) -> some View {
        SaidText(text: version.text, session: session, reveal: .landed).equatable()
    }
}

private struct FoldedReplies<Rows: View>: View {
    let key: String
    let title: Dotted
    @ViewBuilder let rows: Rows
    @Environment(\.roundFolds) private var folds

    var body: some View {
        let open = folds!.open([key])
        Fold(open: open) {
            NoteLine(icon: .said, open: open.wrappedValue) { Text(title) }
        } content: {
            if open.wrappedValue { NoteThread { rows } }
        }
    }
}

/// 收着的一段：写它是哪一段、什么时候说的，点开是全文。
private struct FoldedReply<Full: View>: View {
    let reply: ChatEntry
    let title: String
    @ViewBuilder let full: Full
    @Environment(\.palette) private var palette
    @Environment(\.roundFolds) private var folds

    var body: some View {
        let open = folds!.open(["reply/\(reply.id)"])
        Fold(open: open) {
            NoteLine(icon: .said, open: open.wrappedValue) {
                Text(verbatim: title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if let at = reply.at { Text(verbatim: ChatTime.stamp(at)).foregroundStyle(palette.ink3).fixedSize() }
            }
        } content: {
            if open.wrappedValue { full.padding(.vertical, Spacing.item) }
        }
    }
}
