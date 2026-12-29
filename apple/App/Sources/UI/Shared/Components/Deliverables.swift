import CueStore
import SwiftUI

struct PreviewZoomKey: Hashable {
    let group: String
    let preview: UUID
}

extension EnvironmentValues {
    @Entry var previewZoom: Namespace.ID?
}

struct DeliverableTile: View {
    enum Shape {
        /// 回答里、作品页上的一份：照它自己的比例，多宽由 `WorkRows` 定，最高 `tallest`
        case work(tallest: CGFloat)
        case strip(height: CGFloat)
        case shot(side: CGFloat)
        /// 成果墙的一格：填满这一格的宽，高矮都一样（`DoneFace`）
        case wall
    }

    static let wall: CGFloat = 4 / 3

    static let captionGap = Spacing.tight

    let preview: PreviewItem
    let label: String
    let shape: Shape
    let captioned: Bool
    let zoom: PreviewZoomKey
    let open: (PreviewItem) -> Void
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @State private var look: DeliverableLook?
    @State private var slow = false

    var body: some View {
        Button { open(preview) } label: {
            VStack(alignment: .leading, spacing: Self.captionGap) {
                framed
                if captioned { caption }
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(.card))
        .accessibilityLabel(Dotted(label, state).spoken)
        .accessibilityHint("全屏查看")
        #if os(macOS)
        .help(label)
        #endif
        .look(of: preview, in: box, into: $look)
        .task(id: blank) {
            if blank { try? await Task.sleep(for: Pending.delay) }
            guard !Task.isCancelled, slow != blank else { return }
            withAnimation(Motion.fade) { slow = blank }
        }
        .debugSettling(blank && !slow)
        .layoutValue(key: PreviewAspect.self, value: aspect)
    }

    private var state: String { FileStatus.trouble(preview.key, services.syncing) ?? kind }

    private var kind: String {
        let detail = shown?.detail ?? thumb?.milliseconds.flatMap { DeliverableLooks.clock(Double($0) / 1000) }
        return [preview.kind?.label ?? String(localized: "文件"), detail].compactMap { $0 }.joined(separator: " ")
    }

    private var thumb: Thumbs.Drawn? { services.thumbs[preview.key] }
    private var shown: DeliverableLook? { look ?? DeliverableLooks.cached(preview, box: box) }
    private var pictured: Bool { shown?.image != nil || thumb != nil }
    private var blank: Bool { shown == nil && thumb == nil }

    private var aspect: CGFloat {
        let raw = thumb?.aspect ?? shown?.aspect ?? (preview.kind == .pdf ? 3 / 4 : 4 / 3)
        return switch shape {
        case .work: min(max(raw, Self.narrowest), Self.widestWork)
        case .strip, .shot: raw
        case .wall: Self.wall
        }
    }

    private var isShot: Bool { if case .shot = shape { true } else { false } }

    private var kindIcon: Icon { Self.icon(preview.kind) }

    /// 有画面可看的；文稿、声音只有第一页小样或图标
    static func pictured(_ kind: PreviewKind?) -> Bool { [.image, .video, .web, .model].contains(kind) }

    static func icon(_ kind: PreviewKind?) -> Icon {
        switch kind {
        case .audio: .audio
        case .video: .play
        case .model: .inspect3D
        case .image: .photo
        case nil: .file
        case .web, .markdown, .pdf, .document, .spreadsheet, .presentation, .diff, .text: .document
        }
    }

    private var radius: CGFloat {
        switch shape {
        case .strip(let height) where height < 80: Radius.chip
        default: Radius.block
        }
    }

    @ViewBuilder private var framed: some View {
        switch shape {
        case .work, .wall:
            picture.aspectRatio(aspect, contentMode: .fit)
        case .strip(let height):
            picture.frame(width: (height * aspect).rounded(), height: height)
        case .shot:
            picture.aspectRatio(1, contentMode: .fit)
        }
    }

    private var picture: some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        let waiting = blank && !slow
        let crop: Alignment = isShot ? .center : .top
        let ground: Color = switch (pictured, isShot, waiting) {
        case (true, true, _): palette.mediaGround
        case (false, _, true): .clear
        default: palette.fill
        }
        return Rectangle().fill(ground)
            .overlay(alignment: crop) {
                if pictured {
                    Sharpening(thumb: isShot ? thumb?.detail : thumb?.image, sharp: shown?.image, aspect: isShot ? 1 : thumb?.aspect ?? shown?.aspect, mode: .fill)
                        .overlay { if preview.kind != .video, !isShot, !DeliverableLooks.drawn(preview.kind) { palette.mediaDim } }
                        .allowsHitTesting(false)
                        .transition(.opacity)
                } else if !waiting {
                    VStack(spacing: Spacing.tight) {
                        Image(kindIcon).font(radius < Radius.block ? Glyph.control : Glyph.large)
                        if preview.isMissing { Text(label).font(Typography.caption).lineLimit(1) }
                        if preview.kind == .audio, let detail = shown?.detail { Text(detail).font(Typography.caption) }
                    }
                    .foregroundStyle(palette.ink3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .overlay(alignment: .bottomLeading) { mark.padding(Spacing.item) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(isShot ? palette.mediaEdge : palette.hair, lineWidth: 1))
            .previewSource(zoom, cornerRadius: radius, aspect: isShot ? nil : thumb?.aspect ?? shown?.aspect, crop: isShot ? .detail : .aligned(crop)) { [services, preview, box, whole] in
                await whole?() ?? DeliverableLooks.cached(preview, box: box)?.image ?? services.thumbs[preview.key]?.image
            }
    }

    private static let widest: CGFloat = 200
    /// 再窄、再宽的裁到这么多：整页长截图照原样排只剩一根竖条
    private static let narrowest: CGFloat = 0.46, widestWork: CGFloat = 2.6

    /// 回答里的一份：网页点得进去，录屏写多长；在取、没取成的同别处一样
    @ViewBuilder private var mark: some View {
        if case .work = shape, pictured, services.syncing.fileTransfers[preview.key] == nil {
            switch preview.kind {
            case .video: pill(.play, shown?.detail ?? thumb?.milliseconds.flatMap { DeliverableLooks.clock(Double($0) / 1000) })
            case .web: pill(.pickElement, nil)
            default: EmptyView()
            }
        } else {
            MediaMark(key: preview.key, kind: pictured ? preview.kind : nil)
        }
    }

    private func pill(_ icon: Icon, _ detail: String?) -> some View {
        HStack(spacing: Spacing.tight) {
            Image(icon).font(Glyph.small)
            if let detail { Text(verbatim: detail).font(Typography.caption2Bold) }
        }
        .foregroundStyle(palette.onMedia)
        .padding(.horizontal, detail == nil ? Spacing.glyph : Spacing.item).padding(.vertical, Spacing.glyph)
        .background(palette.mediaScrim, in: .capsule)
    }

    private var whole: (() async -> CGImage?)? {
        guard case .shot(let side) = shape else { return nil }
        return { [services, key = preview.key, scale] in
            await AttachmentLooks.picture(key, pixels: Thumbnail.pixels(height: side, scale: scale), services)
        }
    }

    private var caption: some View {
        Text(unwidowed: label).font(Typography.caption).foregroundStyle(palette.ink2).lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var box: LookBox {
        let pixels = { (points: CGFloat) in Int(points * scale) }
        return switch shape {
        case .work(let tallest): LookBox(width: pixels(tallest * 2), height: pixels(tallest), fills: false, dark: palette.dark)
        case .strip(let height): LookBox(width: 0, height: pixels(height), fills: true, dark: palette.dark)
        case .wall: LookBox(width: pixels(Self.widest), height: pixels(Self.widest / Self.wall), fills: true, dark: palette.dark)
        case .shot(let side): LookBox(width: pixels(side), height: pixels(side), fills: true, framed: true)
        }
    }
}

extension View {
    func previewSource(
        _ key: PreviewZoomKey, cornerRadius: CGFloat, aspect: CGFloat? = nil, crop: PreviewCrop = .aligned(.center), image: @escaping () async -> CGImage?
    ) -> some View {
        modifier(PreviewSource(key: key, radius: cornerRadius, aspect: aspect, crop: crop, image: image))
    }
}

enum PreviewCrop {
    case aligned(Alignment)
    case detail
}

private struct PreviewSource: ViewModifier {
    let key: PreviewZoomKey
    let radius: CGFloat
    let aspect: CGFloat?
    let crop: PreviewCrop
    let image: () async -> CGImage?
    #if os(iOS)
    @Environment(\.previewZoom) private var namespace
    @Environment(\.previewSources) private var sources
    #else
    @Environment(\.previewFlight) private var flight
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        if let namespace {
            content.matchedTransitionSource(id: key, in: namespace)
                .onAppear(perform: register)
                .onChange(of: aspect, register)
        } else {
            content
        }
        #else
        if let flight {
            content.background { PreviewSourceMark(flight: flight, key: key, image: image, aspect: aspect, radius: radius, crop: crop) }
        } else {
            content
        }
        #endif
    }

    #if os(iOS)
    private func register() { sources?.register(key, .init(aspect: aspect, image: image)) }
    #endif
}
