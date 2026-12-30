#if os(iOS)
import CueStore
import SwiftUI

struct TreeRow: View {
    let row: FolderRow
    let touched: Date?
    let selected: Bool
    let action: () -> Void
    @Environment(\.palette) private var palette
    private static let step: CGFloat = 20, tall = RowMetrics.height + Spacing.item

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.group) {
                switch row.kind {
                case .folder: FileGlyph(row.open ? .opened : .folder)
                case .branch: FileGlyph(row.open ? .forkOpened : .fork)
                case .file: FileGlyph(file: row.name).opacity(row.gone ? 0.5 : 1)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Group {
                        switch row.kind {
                        case .folder: Text(verbatim: row.name).foregroundStyle(palette.ink).lineLimit(1).truncationMode(.middle)
                        case .branch: BranchTitle(row.name)
                        case .file: FileName(row.name, gone: row.gone)
                        }
                    }
                    .font(selected ? Typography.bodyBold : Typography.body)
                    if let folder = row.folder, !folder.isEmpty { Text(verbatim: folder).font(Typography.meta).foregroundStyle(palette.ink3).lineLimit(1).truncationMode(.head) }
                }
                Spacer(minLength: Spacing.item)
                Group {
                    if let amount = row.amount { Text(verbatim: amount) } else if let touched, !row.gone { LiveText(style: SessionClock.ago(touched).live(.list)) }
                }
                .font(Typography.meta).foregroundStyle(palette.ink3).fixedSize()
            }
            .padding(.leading, CGFloat(row.depth) * Self.step)
            .frame(minHeight: row.folder == nil ? RowMetrics.height : Self.tall)
            .background(alignment: .leading) {
                HStack(spacing: Self.step - ControlMetrics.stroke) { ForEach(0..<row.depth, id: \.self) { _ in palette.hair.frame(width: ControlMetrics.stroke) } }.padding(.leading, Self.step / 2)
            }
            .contentShape(.rect)
        }
        .buttonStyle(RowStyle(selected: selected))
        .accessibilityLabel(Dotted(row.name, row.gone ? String(localized: "已删除") : row.amount, row.folder).spoken)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(row.kind == .file ? "" : row.open ? String(localized: "已展开") : String(localized: "已收起"))
    }
}

/// 名字深、后缀浅；删掉的划掉。
struct FileName: View {
    let name: String
    let gone: Bool
    @Environment(\.palette) private var palette
    @Environment(\.searchHighlight) private var words

    init(_ name: String, gone: Bool = false) { (self.name, self.gone) = (name, gone) }

    var body: some View {
        Text(shown).strikethrough(gone, color: palette.ink3).lineLimit(1).truncationMode(.middle)
    }

    private var shown: AttributedString {
        let suffix = (name as NSString).pathExtension, stem = suffix.isEmpty || name.count == suffix.count + 1 ? name.count : name.count - suffix.count - 1
        var shown = Highlight.matches(name, words)
        let dot = shown.index(shown.startIndex, offsetByCharacters: stem)
        shown[..<dot].foregroundColor = gone ? palette.ink3 : palette.ink
        shown[dot...].foregroundColor = palette.ink3
        return shown
    }
}

/// 分支：分类那一截（`feat/`）浅、名字深，同后缀反过来。会话的标题里也可能有斜线，不拆。
struct BranchTitle: View {
    let name: String
    @Environment(\.palette) private var palette

    init(_ name: String) { self.name = name }

    var body: some View {
        let kind = name.parentPath.allSatisfy { $0.isASCII && !$0.isWhitespace } ? name.prefix(name.count - name.lastPart.count) : ""
        Text("\(Text(verbatim: String(kind)).foregroundStyle(palette.ink3))\(Text(verbatim: String(name.dropFirst(kind.count))).foregroundStyle(palette.ink))").lineLimit(1).truncationMode(.middle)
    }
}

/// 一行小字里说它在哪一支
struct BranchName: View {
    let branch: FolderBranch

    init(_ branch: FolderBranch) { self.branch = branch }

    var body: some View {
        HStack(spacing: Spacing.hair) {
            Image(.branch).readerHidden(true)
            Text(verbatim: branch.name).lineLimit(1).truncationMode(.middle)
        }
    }
}

struct HitRow: View {
    let hit: FolderHit
    let branch: FolderBranch?
    let words: String
    let selected: Bool
    let open: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        let folder = hit.file.path.homePath.parentPath
        Button(action: open) {
            HStack(alignment: .top, spacing: Spacing.group) {
                FileGlyph(file: hit.file.path.lastPart).padding(.top, Spacing.hair)
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    FileName(hit.file.path.lastPart).font(selected ? Typography.bodyBold : Typography.body)
                    if let text = hit.text { Text(Highlight.matches(text, words)).font(Typography.codeNote).foregroundStyle(palette.ink2).lineLimit(2) }
                    HStack(spacing: Spacing.tight) {
                        if let branch { BranchName(branch).layoutPriority(1) }
                        if branch != nil, !folder.isEmpty { Dot() }
                        if !folder.isEmpty { Text(verbatim: folder).lineLimit(1).truncationMode(.head) }
                    }
                    .font(Typography.meta).foregroundStyle(palette.ink3)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, Spacing.item).contentShape(.rect)
        }
        .buttonStyle(RowStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif
