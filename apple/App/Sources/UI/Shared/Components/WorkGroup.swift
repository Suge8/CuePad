import CueStore
import CueText
import SwiftUI

/// 挨着写的几份：看得见样子的照各自的比例排成行（`WorkRows`），文稿、声音、没取到的各是一张小卡。
struct WorkGroup: View {
    let works: [Work]
    let zoom: String
    var tallest = Self.tallest
    let open: (PreviewItem) -> Void
    let reply: (PreviewItem) -> Void

    #if os(macOS)
    static let tallest: CGFloat = 420, wall: CGFloat = 240, past: CGFloat = 160
    #else
    static let tallest: CGFloat = 340, wall: CGFloat = 200, past: CGFloat = 120
    #endif

    private var runs: [[Work]] {
        works.reduce(into: []) { runs, work in
            if runs.last?.last?.isPicture == work.isPicture { runs[runs.count - 1].append(work) } else { runs.append([work]) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WorkRows.gap) {
            ForEach(runs, id: \.[0].id) { run in
                if run[0].isPicture {
                    WorkRows(tallest: tallest) { ForEach(run) { tile($0) } }
                } else {
                    ForEach(run) { card($0) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 只有一份时，旁边那句话就是它的说明；几份并着才各写名字，好说「第二张」是哪张
    private func tile(_ work: Work) -> some View {
        DeliverableTile(preview: work.shown, label: work.name, shape: .work(tallest: tallest * WorkRows.give), captioned: works.count > 1, zoom: key(work), open: open)
            .modifier(Replies(work: work, reply: reply))
    }

    private func card(_ work: Work) -> some View {
        WorkCard(work: work, zoom: key(work), open: open).modifier(Replies(work: work, reply: reply))
    }

    private func key(_ work: Work) -> PreviewZoomKey { PreviewZoomKey(group: zoom, preview: work.shown.id) }
}

/// 还没到、没取到的点不开，也引用不了。
private struct Replies: ViewModifier {
    let work: Work
    let reply: (PreviewItem) -> Void

    func body(content: Content) -> some View {
        if let item = work.item, !item.isMissing {
            content.contextMenu { Button(LocalizedStringResource("回复", table: "Menu"), icon: .reply) { reply(item) }.menuIcons() }
        } else {
            content.disabled(true)
        }
    }
}

extension Work {
    fileprivate var isPicture: Bool { item?.isMissing != true && DeliverableTile.pictured(kind) }

    /// 正说着、还没存下的，先照写的路径摆出一格
    fileprivate var shown: PreviewItem {
        item ?? PreviewItem(id: PreviewItem.id(of: path, in: UUID(uuid: UUID_NULL)), sessionID: "", hash: "", name: path, title: name, byteCount: 0, createdAt: .distantPast)
    }
}

/// 一段话里写到的那几份，摆在写着的那一处。
struct WrittenWorks: View {
    let works: [WorkReference]
    /// 这段话里的全部：点开一份，左右翻的是它们
    let among: [WorkReference]
    let spoken: UUID
    var tallest = WorkGroup.tallest
    @Environment(\.works) private var session

    var body: some View {
        if let session { ChatWorks(works: session.written(works, in: spoken), among: session.written(among, in: spoken), entry: spoken, tallest: tallest) }
    }
}

/// 没写在话里的那几份，排在那条回答末尾。
struct UnwrittenWorks: View {
    let reply: UUID
    @Environment(\.works) private var session

    var body: some View {
        if let works = session?.unwritten(in: reply), !works.isEmpty { ChatWorks(works: works, among: works, entry: reply) }
    }
}

/// 对话里的几份作品：点开全屏看，引用、批注到 `entry` 那一条上。
struct ChatWorks: View {
    let works: [Work]
    let among: [Work]
    let entry: UUID
    var tallest = WorkGroup.tallest
    @Environment(\.works) private var session
    @Environment(\.chatAnchor) private var anchor
    @Environment(\.chatRow) private var row
    @Environment(\.chatRun) private var run
    @Environment(Workspace.self) private var workspace
    @Environment(\.openPreview) private var openPreview
    @State private var stand = WorkStand()

    var body: some View {
        let shown = works.compactMap(\.item?.id)
        WorkGroup(works: works, zoom: entry.uuidString, tallest: tallest) {
            openPreview?(PreviewOpening(preview: $0, batch: among.compactMap(\.item).filter { !$0.isMissing }, group: entry.uuidString))
        } reply: {
            if let session { workspace.quote($0, in: entry, of: session.session) }
        }
        .padding(.vertical, Spacing.tight)
        // 那一条从哪起问排版的记录（排好它才量得到里面的，两样出自同一次）。不给每一条都挂坐标空间来量：长对话每条一层，滚动白费
        .onGeometryChange(for: Placed?.self) { [anchor, row, run] in
            let place = $0.frame(in: .named(chatContentSpace))
            return anchor?.top(of: row, in: run).map { Placed(works: shown, top: place.minY - $0, height: place.height) }
        } action: { [anchor, row, stand] in if let placed = $0 { stand.shows(placed, in: row, on: anchor) } }
    }

    /// 从那一条的上沿往下多远
    fileprivate nonisolated struct Placed: Equatable {
        let works: [UUID]
        let top: CGFloat
        let height: CGFloat
    }
}

/// 对话里的一组作品摆在哪一条里、离那一条的上沿多远，报给 `ChatAnchor`。画它的视图拿着：视图在就在，没了跟着撤，换一个视图来画同一组时各撤各的。
/// 不在 `onDisappear` 里撤：手机上被推进来的页盖住也算 disappear，返回时位置没变、系统不再报，从作品页点回来就停不到那一份上。
private final class WorkStand {
    private let id = UUID()
    private var anchor: ChatAnchor?

    func shows(_ placed: ChatWorks.Placed, in row: UUID?, on anchor: ChatAnchor?) {
        self.anchor = anchor
        anchor?.shows(id, placed.works, in: row, top: placed.top, height: placed.height)
    }

    deinit { anchor?.drops(id) }
}

/// 几张画面排成行，排满一栏：一行里一样高、各照自己的比例，最高 `tallest`；再高一点（`give`）就满一栏的也撑满，不在右边差一小截。
/// 哪张的短边会小于 `smallest` 就多分一行，张数少、画面大的在上面。
struct WorkRows: Layout {
    let tallest: CGFloat

    nonisolated static let gap = Spacing.item, give: CGFloat = 1.15
    #if os(macOS)
    nonisolated private static let smallest: CGFloat = 110
    #else
    nonisolated private static let smallest: CGFloat = 84
    #endif

    private func rows(_ proposal: ProposedViewSize, _ subviews: Subviews) -> [[(view: LayoutSubview, width: CGFloat)]] {
        let room = proposal.width ?? .infinity, count = subviews.count
        func split(into rows: Int) -> [[(view: LayoutSubview, width: CGFloat)]] {
            (0..<rows).map { row in
                let views = subviews[row * count / rows..<(row + 1) * count / rows], aspects = views.map { $0[PreviewAspect.self] }
                let full = (room - Self.gap * CGFloat(views.count - 1)) / aspects.reduce(0, +), height = full <= tallest * Self.give ? full : tallest
                return zip(views, aspects).map { ($0, ($1 * height).rounded(.down)) }
            }
        }
        func legible(_ row: [(view: LayoutSubview, width: CGFloat)]) -> Bool {
            row.count == 1 || row.allSatisfy { min($0.width, $0.width / $0.view[PreviewAspect.self]) >= Self.smallest }
        }
        return (1...max(count, 1)).lazy.map(split).first { $0.allSatisfy(legible) } ?? []
    }

    private func height(_ row: [(view: LayoutSubview, width: CGFloat)]) -> CGFloat {
        row.map { $0.view.sizeThatFits(ProposedViewSize(width: $0.width, height: nil)).height }.max() ?? 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(proposal, subviews)
        return CGSize(
            width: rows.map { $0.reduce(-Self.gap) { $0 + $1.width + Self.gap } }.max() ?? 0,
            height: rows.reduce(-Self.gap) { $0 + height($1) + Self.gap })
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(proposal, subviews) {
            var x = bounds.minX
            for (view, width) in row {
                view.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: width, height: nil))
                x += width + Self.gap
            }
            y += height(row) + Self.gap
        }
    }
}

nonisolated struct PreviewAspect: LayoutValueKey {
    static let defaultValue: CGFloat = 4 / 3
}

/// 没有画面可看的一份：第一页的小样或图标，名字，是什么。没取到的写明为什么。
private struct WorkCard: View {
    let work: Work
    let zoom: PreviewZoomKey
    let open: (PreviewItem) -> Void
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @State private var look: DeliverableLook?

    /// 手机上与图同宽，宽屏上不拉成一长条
    private static let widest: CGFloat = 420

    var body: some View {
        let item = work.shown, file = services.store.files.fileURL(for: item.key)
        let status = FileStatus.line(name: item.name, file: file, key: item.key, services.syncing)
        let detail = missing ?? (services.syncing.fileTransfers[item.key] == nil ? length : nil) ?? status.detail
        Button { open(item) } label: {
            FileFace(name: work.name, detail: detail, progress: status.progress) { page(item) }
        }
        .buttonStyle(PressStyle(.card))
        .frame(maxWidth: Self.widest)
        .look(of: item, in: LookBox(width: Int(Self.page.width * scale), height: Int(Self.page.height * scale), fills: true, dark: palette.dark), into: $look)
        .accessibilityLabel(Dotted(work.name, detail).spoken)
        #if os(macOS)
        .help(work.path)
        #endif
    }

    private static let page = CGSize(width: 32, height: 40)

    @ViewBuilder private func page(_ item: PreviewItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.chip)
        ZStack {
            if let image = look?.image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
                    .frame(width: Self.page.width, height: Self.page.height, alignment: .top)
                    .clipShape(shape).overlay(shape.strokeBorder(palette.hair))
                    .transition(.opacity)
            } else {
                Image(DeliverableTile.icon(work.kind)).font(Glyph.large).foregroundStyle(palette.ink3)
            }
        }
        .previewSource(zoom, cornerRadius: Radius.chip) { [look] in look?.image }
    }

    /// 声音写多长，不写多大
    private var length: String? { work.kind == .audio ? look?.detail.map { Dotted(PreviewKind.audio.label, $0).visible } : nil }

    private var missing: String? {
        guard let item = work.item, item.isMissing else { return nil }
        let limit = AttachmentFiles.maxBytes
        return item.byteCount > limit
            ? String(localized: "无法显示：超过 \(limit.formatted(.byteCount(style: .file)))") : String(localized: "无法显示：Mac 上没有这个文件")
    }
}
