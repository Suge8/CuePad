import AVFoundation
import CueEditor
import CueStore
import CueText
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import WebKit

nonisolated struct DeliverableLook: Sendable {
    var image: CGImage?
    var aspect: CGFloat?
    var detail: String?
}

nonisolated struct LookBox: Hashable, Sendable {
    var width: Int
    var height: Int
    var fills: Bool
    var framed = false
    var dark = false

    private static let longestFactor = 4

    func longestSide(of size: CGSize) -> Int {
        guard size.width > 0, size.height > 0 else { return max(width, height) }
        let longest = max(size.width, size.height)
        let byHeight = CGFloat(height) / size.height
        guard width > 0 else { return Int((byHeight * longest).rounded(.up)) }
        let byWidth = CGFloat(width) / size.width
        let scale = fills ? max(byWidth, byHeight) : min(byWidth, byHeight)
        return min(Int((scale * longest).rounded(.up)), Self.longestFactor * max(width, height))
    }

    /// 先交给系统缩略图的框（它总是整张放进框里）：不限宽时是边长为高 4 倍的方框（视频、文稿没有更宽的），出来的再缩回框——
    /// 系统按最长边缓存缩略图，要 4h×h 的扁框会把竖版的一张小图记在这个尺寸下，全屏页随后要同边长的方框时拿到的就是它，糊。
    /// 铺满的框里比例与框不同的（竖版 PDF、竖拍视频）这样出得太小，见 `DeliverableLooks.systemThumbnail`。
    var fitting: CGSize {
        width > 0 ? CGSize(width: width, height: height) : CGSize(width: Self.longestFactor * height, height: Self.longestFactor * height)
    }
}

/// 解码与系统缩略图不在主线程；网页快照（`WebPage`）与 Markdown 首屏（`ImageRenderer`）只能在主线程上起，新出一张排在这一帧画上屏之后（`NextFrame.drawn`）：排在这一帧提交之前的话，起网页进程那几十毫秒就压在页面出来的这一帧上（第一次打开 Cue 页，结果卡里点名的网页还没有快照）。
/// 出好的画面按"哈希 + 框"存一份到磁盘（`LookFiles`），也留在内存里（按解码后的字节最多约 32 MB，超了与系统内存紧张时自动清）：每次启动后第一次打开 Cue 页不再把几十张原图重新解一遍（真实库上一次约 650ms 的后台 CPU，与主线程抢核），同一份在别处再出现、滚走再滚回来都不重读，第一帧就是它该有的比例。
enum DeliverableLooks {
    private final class Entry {
        let look: DeliverableLook
        init(_ look: DeliverableLook) { self.look = look }
    }

    private static let memory = {
        let cache = NSCache<NSString, Entry>()
        cache.totalCostLimit = 32 << 20
        return cache
    }()

    static func cached(_ preview: PreviewItem, box: LookBox) -> DeliverableLook? {
        memory.object(forKey: key(preview, box) as NSString)?.look
    }

    static func load(_ preview: PreviewItem, file: URL, box: LookBox, scale: CGFloat, _ services: AppServices) async -> DeliverableLook {
        if let cached = cached(preview, box: box) { return cached }
        let key = key(preview, box), caches = services.store.files.caches, thumb = services.thumbs[preview.key]?.image
        async let detail = detail(preview, file: file)
        var look = DeliverableLook()
        if let stored = await LookFiles.image(key, in: caches) {
            look.image = stored
        } else {
            await NextFrame.drawn()
            if var made = await image(preview, file: file, box: box, scale: scale, caches: caches) {
                if box.framed { made = await framed(made, box, like: thumb) }
                look.image = made
                await LookFiles.store(made, as: key, in: caches)
            }
        }
        look.detail = await detail
        look.aspect = look.image.flatMap { $0.height > 0 ? CGFloat($0.width) / CGFloat($0.height) : nil }
        memory.setObject(Entry(look), forKey: key as NSString, cost: look.image.map { $0.bytesPerRow * $0.height } ?? 0)
        return look
    }

    /// 没裁过的整张：方格点开时从它飞出去
    static func whole(_ preview: PreviewItem, box: LookBox, scale: CGFloat, _ services: AppServices) async -> CGImage? {
        guard let file = services.store.files.fileURL(for: preview.key) else { return services.thumbs[preview.key]?.image }
        return await image(preview, file: file, box: box, scale: scale, caches: services.store.files.caches) ?? services.thumbs[preview.key]?.image
    }

    @concurrent private static func framed(_ image: CGImage, _ box: LookBox, like thumb: CGImage?) async -> CGImage {
        let measured = thumb ?? image, region = detailRegion(measured, aspect: CGFloat(box.width) / CGFloat(box.height))
        let scale = CGAffineTransform(scaleX: CGFloat(image.width) / CGFloat(measured.width), y: CGFloat(image.height) / CGFloat(measured.height))
        return image.cropping(to: region.applying(scale)) ?? image
    }

    private static func image(_ preview: PreviewItem, file: URL, box: LookBox, scale: CGFloat, caches: URL) async -> CGImage? {
        switch preview.kind {
        case .image: await decode(file, box: box)
        case .web: if let snapshot = await PageSnapshots.png(for: preview, file: file, caches: caches) { await decode(snapshot, box: box) } else { nil }
        case .markdown: await markdown(file, box: box)
        case .diff, .text: await code(file, diff: preview.kind == .diff, box: box)
        case .audio: nil
        default: await systemThumbnail(file, box: box, scale: scale)
        }
    }

    private static func detail(_ preview: PreviewItem, file: URL) async -> String? {
        switch preview.kind {
        case .audio, .video: await duration(file)
        case .pdf: await pageCount(file).map { String(localized: "\($0) 页") }
        default: nil
        }
    }

    private static func key(_ preview: PreviewItem, _ box: LookBox) -> String {
        let page = drawn(preview.kind) ? "-\(pageLook)\(box.dark ? "-dark" : "")" : ""
        return "\(preview.hash)@\(box.width)x\(box.height)\(box.fills ? "fill" : "fit")\(box.framed ? "-framed" : "")\(page)"
    }

    private static let pageLook = "faded"

    static func drawn(_ kind: PreviewKind?) -> Bool { [.markdown, .diff, .text].contains(kind) }

    /// 沿长的那一边挪到细节最多的地方：截图与页面上有字、有控件的地方细节多，空白的底没有，页面的标题与表单、几张方案图各自不同的那一块都落在框里。
    /// 不用 Vision 的注意力显著热图：白底页面上它热成一大片，按重心居中常落在两块内容之间的空白上；模拟器上请求出错，截图、录屏里全落到兜底。
    /// Mac 全屏页飞回点名图时照它算缩略图露出的是整张的哪一块（`PreviewCrop.detail`）。
    nonisolated static func detailRegion(_ image: CGImage, aspect: CGFloat) -> CGRect {
        let width = image.width, height = image.height
        let tall = CGFloat(width) / CGFloat(height) < aspect
        let cropWidth = tall ? width : Int(CGFloat(height) * aspect)
        let cropHeight = tall ? Int(CGFloat(width) / aspect) : height
        let along = tall ? height : width, span = tall ? cropHeight : cropWidth
        let start = detail(image, rows: tall).map { profile in
            let first = window(in: profile, covering: CGFloat(span) / CGFloat(along))
            return Int(CGFloat(first) / CGFloat(profile.count) * CGFloat(along))
        } ?? (along - span) / 2
        let offset = min(max(start, 0), along - span)
        return tall ? CGRect(x: 0, y: offset, width: cropWidth, height: cropHeight) : CGRect(x: offset, y: 0, width: cropWidth, height: cropHeight)
    }

    nonisolated private static func window(in sums: [Double], covering: CGFloat) -> Int {
        let length = max(1, min(sums.count, Int((covering * CGFloat(sums.count)).rounded())))
        let totals = (0...(sums.count - length)).map { sums[$0..<$0 + length].reduce(0, +) }
        let best = totals.max() ?? 0
        let near = totals.indices.filter { totals[$0] >= best * (1 - detailSlack) }
        return near[near.count / 2]
    }

    nonisolated private static let detailSlack = 0.02
    nonisolated private static let detailSide = 64

    nonisolated private static func detail(_ image: CGImage, rows: Bool) -> [Double]? {
        let ratio = CGFloat(max(image.width, image.height)) / CGFloat(min(image.width, image.height))
        let long = Int((CGFloat(detailSide) * ratio).rounded())
        let width = rows ? detailSide : long, height = rows ? long : detailSide
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ).map { $0.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height)) } != nil
        }
        guard drawn else { return nil }
        var sums = [Double](repeating: 0, count: rows ? height : width)
        for y in 0..<height - 1 {
            for x in 0..<width - 1 {
                let here = Int(pixels[y * width + x])
                let change = abs(here - Int(pixels[y * width + x + 1])) + abs(here - Int(pixels[(y + 1) * width + x]))
                sums[rows ? y : x] += Double(change)
            }
        }
        return sums
    }

    /// 只读开头一段，首屏之外的字不进排版。
    /// 渲染成缩略图的那一页的页边：照纸上文档的页边比例留（缩到卡上看着像一页纸），与界面的间距档无关。
    private static let markdownMargin: CGFloat = 20

    private static func markdown(_ file: URL, box: LookBox) async -> CGImage? {
        guard let source = await head(of: file) else { return nil }
        let palette = Palette(dark: box.dark)
        return rendered(MarkdownText(source: source, style: .document).padding(Self.markdownMargin), palette: palette, box: box)
    }

    /// 系统给纯文本的缩略图是一页纸上的几粒小字，缩进卡片就是一张白纸。
    private static func code(_ file: URL, diff: Bool, box: LookBox) async -> CGImage? {
        guard let source = await head(of: file) else { return nil }
        let palette = Palette(dark: box.dark)
        guard diff else {
            let lines = source.split(separator: "\n", omittingEmptySubsequences: false).prefix(codeLines).joined(separator: "\n")
            return rendered(Text(verbatim: lines).font(Typography.diff()).foregroundStyle(palette.ink).padding(Self.markdownMargin), palette: palette, box: box)
        }
        let parsed = await parse(source)
        let layout = DiffLayout(parsed, viewport: markdownPage.width)
        let rows = VStack(alignment: .leading, spacing: 0) {
            ForEach(parsed.lines.prefix(codeLines)) { DiffRow(line: $0, layout: layout) }
        }
        return rendered(rows, palette: palette, box: box)
    }

    private static let codeLines = 18

    @concurrent private static func parse(_ source: String) async -> UnifiedDiff { UnifiedDiff(source) }

    private static func rendered(_ content: some View, palette: Palette, box: LookBox) -> CGImage? {
        let page = content
            .frame(width: markdownPage.width, height: markdownPage.height, alignment: .topLeading)
            .clipped()
            .mask {
                LinearGradient(
                    stops: [.init(color: .black, location: 1 - pageFade / markdownPage.height), .init(color: .clear, location: 1)],
                    startPoint: .top, endPoint: .bottom)
            }
            .background(palette.paper)
            .environment(\.colorScheme, palette.dark ? .dark : .light)
        let renderer = ImageRenderer(content: page)
        renderer.scale = CGFloat(box.longestSide(of: markdownPage)) / markdownPage.width
        return renderer.cgImage
    }

    private static let pageFade: CGFloat = 36
    static let markdownPage = CGSize(width: 360, height: 270)

    @concurrent private static func head(of file: URL) async -> String? {
        (try? PreviewFile.text(of: file)).map { String($0.prefix(3000)) }
    }

    @concurrent private static func decode(_ file: URL, box: LookBox) async -> CGImage? {
        Thumbnails.decoded(at: file, longestSide: box.longestSide(of:))
    }

    @concurrent private static func pageCount(_ file: URL) async -> Int? {
        CGPDFDocument(file as CFURL).map(\.numberOfPages)
    }

    /// 系统缩略图只会整张放进框里：先按框要一张，铺满框还不够大（比例与框不同，如竖版 PDF 放进横的主图）就按它的比例算出要多大再要一张，
    /// 不一上来就按最大可能要（Mac 主图那样要会渲出五千多像素见方的一页）。
    private static func systemThumbnail(_ file: URL, box: LookBox, scale: CGFloat) async -> CGImage? {
        guard let first = await Thumbnails.system(at: file, fitting: box.fitting, scale: scale, icons: false) else { return nil }
        let longest = box.longestSide(of: CGSize(width: first.width, height: first.height))
        let image = longest > max(first.width, first.height)
            ? await Thumbnails.system(at: file, fitting: CGSize(width: longest, height: longest), scale: scale, icons: false) ?? first : first
        return await Thumbnails.shrunk(image, to: longest)
    }

    static func duration(_ file: URL) async -> String? {
        (try? await AVURLAsset(url: file).load(.duration)).flatMap { clock($0.seconds) }
    }

    static func clock(_ seconds: Double) -> String? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        let pattern: Duration.TimeFormatStyle.Pattern = seconds >= 3600 ? .hourMinuteSecond : .minuteSecond
        return Duration.seconds(seconds.rounded()).formatted(.time(pattern: pattern))
    }
}

extension View {
    func look(of preview: PreviewItem, in box: LookBox, into look: Binding<DeliverableLook?>) -> some View {
        modifier(LookLoader(preview: preview, box: box, look: look))
    }
}

private struct LookLoader: ViewModifier {
    let preview: PreviewItem
    let box: LookBox
    @Binding var look: DeliverableLook?
    @Environment(AppServices.self) private var services
    @Environment(\.displayScale) private var scale
    @Environment(\.chatAnchor) private var anchor
    @Environment(\.chatRow) private var row
    @State private var file: URL?

    private struct Request: Equatable {
        let file: URL?
        let box: LookBox
    }

    func body(content: Content) -> some View {
        // 还没到、没取到的没有原件可要
        let covered = preview.isMissing || services.thumbs[preview.key] != nil && CGFloat(box.height) / scale <= Thumb.enough
        content
            .original(of: preview.key, covered ? nil : .visible, into: $file)
            .task(id: Request(file: file, box: box)) {
                guard let file else { return }
                let waited = DeliverableLooks.cached(preview, box: box) == nil
                let loaded = await DeliverableLooks.load(preview, file: file, box: box, scale: scale, services)
                guard !Task.isCancelled else { return }
                // 对话里整个在眼前上面的不淡入：看不见，比例变了却带着整栏一起动，正在读的跟着晃
                withAnimation(waited && anchor?.passed(preview.id, in: row) != true ? Motion.fade : nil) { look = loaded }
            }
            .debugSettling(file != nil && look == nil)
    }
}
