import CueStore
import CueText
import SwiftUI

struct ChatImages: View {
    let hashes: [String]
    var trip = BubbleTrip.arrived
    var edge = HorizontalEdge.trailing
    var side: CGFloat = 120
    var columns = 2...3
    var collapsed = false
    @Environment(Workspace.self) private var workspace
    @Environment(\.openPreview) private var openPreview

    private var singleWidth: CGFloat { side * 2.5 }
    /// 只有一段视频时高一些：手机录屏是细长的，照图片的高只剩一条
    private var film: Bool { hashes.count == 1 && PreviewKind(fileName: hashes[0]) == .video }
    private static let filmSide: CGFloat = 220

    private var group: String { "chat-" + hashes.joined(separator: ",") }

    var body: some View {
        let shown = collapsed ? min(hashes.count, columns.upperBound) : hashes.count
        TileRows(side: side, columns: columns, edge: edge) {
            ForEach(0..<shown, id: \.self) { index in
                ChatImage(
                    hash: hashes[index], side: film ? Self.filmSide : side, fitWidth: hashes.count == 1 ? singleWidth : nil,
                    more: index == shown - 1 ? hashes.count - shown : 0,
                    zoom: PreviewZoomKey(group: group, preview: PreviewItem.id(of: hashes[index]))
                ) { open(hashes[index]) }
                .transition(.opacity)
            }
        }
        .opacity(trip.opacity)
    }

    private func open(_ hash: String) {
        workspace.openAttachment(DraftFile(key: hash, name: ""), among: hashes.map { DraftFile(key: $0, name: "") }, group: group, with: openPreview)
    }
}

private struct TileRows: Layout {
    let side: CGFloat
    let columns: ClosedRange<Int>
    let edge: HorizontalEdge
    private static let gap = Spacing.tight

    private func grid(_ proposal: ProposedViewSize, _ subviews: Subviews) -> (columns: Int, tile: CGSize) {
        let width = proposal.width ?? .infinity
        let fitting = Int(min((width + Self.gap) / (side + Self.gap), CGFloat(columns.upperBound)))
        let count = min(subviews.count, max(columns.lowerBound, fitting))
        let share = max(0, (width - Self.gap * CGFloat(count - 1)) / CGFloat(count))
        return (count, subviews[0].sizeThatFits(ProposedViewSize(width: count == 1 ? share : min(side, share.rounded(.down)), height: nil)))
    }

    private func span(_ count: Int, _ length: CGFloat) -> CGFloat { CGFloat(count) * (length + Self.gap) - Self.gap }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (columns, tile) = grid(proposal, subviews)
        return CGSize(width: span(columns, tile.width), height: span((subviews.count + columns - 1) / columns, tile.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (columns, tile) = grid(proposal, subviews)
        for (index, subview) in subviews.enumerated() {
            let (row, column) = index.quotientAndRemainder(dividingBy: columns)
            let inRow = min(columns, subviews.count - row * columns)
            let start = edge == .leading ? bounds.minX : bounds.maxX - span(inRow, tile.width)
            subview.place(
                at: CGPoint(x: start + CGFloat(column) * (tile.width + Self.gap), y: bounds.minY + CGFloat(row) * (tile.height + Self.gap)),
                proposal: ProposedViewSize(tile))
        }
    }
}

private struct ChatImage: View {
    let hash: String
    let side: CGFloat
    let fitWidth: CGFloat?
    let more: Int
    let zoom: PreviewZoomKey
    let open: () -> Void
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale

    private var kind: PreviewKind? { PreviewKind(fileName: hash) }

    var body: some View {
        Button(action: open) {
            Thumbnail(hash: hash, height: side, cornerRadius: Radius.block, fitWidth: fitWidth)
                .background(palette.paper, in: .rect(cornerRadius: Radius.block))
                .previewSource(zoom, cornerRadius: Radius.block) { [services, hash, side, scale] in
                    await AttachmentLooks.picture(hash, pixels: Thumbnail.pixels(height: side, scale: scale), services)
                }
                .overlay(alignment: .bottomLeading) { MediaMark(key: hash, kind: kind, worded: kind == .video).padding(Spacing.item) }
                .overlay {
                    if more > 0 {
                        Text(verbatim: "+\(more)").font(Typography.bodyBold).foregroundStyle(palette.onMedia)
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(palette.mediaScrim, in: .rect(cornerRadius: Radius.block))
                            .transition(.opacity)
                    }
                }
        }
        .buttonStyle(PressStyle(.card))
        .accessibilityLabel(more > 0 ? Text("图片，另有 \(more) 张") : Text(verbatim: kind?.label ?? ""))
        .accessibilityHint("查看大图")
    }
}

struct ChatFiles: View {
    let files: [DraftFile]
    var trip = BubbleTrip.arrived
    @Environment(\.palette) private var palette

    private static var maxWidth: CGFloat { 300 }

    var body: some View {
        VStack(alignment: .trailing, spacing: Spacing.tight) {
            ForEach(files) { file in
                FileChip(key: file.key, name: file.name, among: files, group: "chat-files-" + files.map(\.key).joined(separator: ","))
                    .background(palette.paper, in: .rect(cornerRadius: Radius.block))
                    .frame(maxWidth: Self.maxWidth)
            }
        }
        .opacity(trip.opacity)
    }
}

extension PreviewItem {
    init?(attachment file: DraftFile) {
        guard let parts = AttachmentKey.parts(file.key) else { return nil }
        let name = AttachmentKey.make(hash: parts.hash, name: file.name) == file.key ? file.name : file.name + "." + parts.format
        self.init(
            id: Self.id(of: file.key), sessionID: "", hash: parts.hash, name: file.name.isEmpty ? "image.\(parts.format)" : name,
            title: file.name.nonEmpty ?? file.kind?.label ?? "", byteCount: 0, createdAt: .now)
    }

    static func id(of key: String) -> UUID {
        let hex = Array(key.prefix(32))
        let groups = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(hex[$0]) }
        return UUID(uuidString: groups.joined(separator: "-")) ?? UUID()
    }
}
