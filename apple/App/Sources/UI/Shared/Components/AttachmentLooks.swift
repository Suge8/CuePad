import CueEditor
import CueStore
import CueSync
import CueText
import SwiftUI

@MainActor
enum AttachmentLooks {
    static func follow(_ services: AppServices, in view: CueTextView) -> Task<Void, Never> {
        let (wanted, want) = AsyncStream<String>.makeStream()
        view.fileIcon = { Icon.file(named: $0).platformImage }
        view.fileStatus = { [services] key, name, file in FileStatus.line(name: name, file: file, key: key, services.syncing) }
        view.thumb = { [thumbs = services.thumbs] key in thumbs[key].map { ($0.image, $0.size) } }
        view.wantsOriginal = { want.yield($0) }
        return Task { [weak view] in
            let redraws = Task {
                for await _ in Observations({ (services.syncing.fileTransfers, services.syncing.fileWait, services.thumbs.latest) }) { view?.refreshAttachments() }
            }
            var fetches: [String: Task<Void, Never>] = [:]
            for await key in wanted where fetches[key] == nil {
                fetches[key] = Task {
                    if (try? await services.original(key, .visible)) != nil { view?.refreshAttachments() }
                    fetches[key] = nil
                }
            }
            redraws.cancel()
            fetches.values.forEach { $0.cancel() }
        }
    }

    static func picture(_ key: String, pixels: Int = 1200, _ services: AppServices) async -> CGImage? {
        if let file = services.store.files.fileURL(for: key), let image = await decode(file, pixels: pixels) { return image }
        return services.thumbs[key]?.image
    }

    @concurrent fileprivate static func decode(_ file: URL, pixels: Int) async -> CGImage? {
        if AttachmentKey.isImage(file.lastPathComponent) { return Thumbnails.image(at: file, maxPixel: pixels) }
        return await Thumbnails.system(at: file, fitting: CGSize(width: pixels, height: pixels), scale: 2, icons: false)
    }
}

extension Workspace {
    func openAttachment(_ file: DraftFile, among files: [DraftFile] = [], group: String, with opener: PreviewOpener?) {
        let batch = (files.isEmpty ? [file] : files).compactMap(PreviewItem.init(attachment:))
        guard let opened = batch.first(where: { $0.key == file.key }) else { return }
        let opening = PreviewOpening(preview: opened, batch: batch, group: group)
        if let opener { return opener(opening) }
        preview = opening
        #if os(macOS)
        services.windowShell?.show()
        #endif
    }
}

extension View {
    /// 画着一份附件的地方（懒加载的列表里是快滚到时）都经这里要原件：到了写进 `file`，滑走就不要了。`urgency` 为 nil 是小图已够清楚，不取。
    /// 没取成的停着，等他点了再试才再要。
    func original(of key: String, _ urgency: FileUrgency? = .visible, into file: Binding<URL?>) -> some View {
        modifier(Original(key: key, urgency: urgency, file: file))
    }

    func picture(of key: String, pixels: Int, covered: Bool, into image: Binding<CGImage?>) -> some View {
        modifier(PictureLoader(key: key, pixels: pixels, covered: covered, image: image))
    }
}

private struct Original: ViewModifier {
    let key: String
    let urgency: FileUrgency?
    @Binding var file: URL?
    @Environment(AppServices.self) private var services
    @State private var asked: String?

    private struct Ask: Equatable {
        let key: String
        let urgency: FileUrgency?
        let failed: Bool
    }

    func body(content: Content) -> some View {
        let failed = if case .failed = services.syncing.fileTransfers[key] { true } else { false }
        content.task(id: Ask(key: key, urgency: urgency, failed: failed)) {
            if let asked, asked != key { file = nil }
            asked = key
            guard let urgency, !failed, let url = try? await services.original(key, urgency), !Task.isCancelled else { return }
            file = url
        }
    }
}

private struct PictureLoader: ViewModifier {
    let key: String
    let pixels: Int
    let covered: Bool
    @Binding var image: CGImage?
    @State private var file: URL?

    private struct Request: Equatable {
        let file: URL?
        let pixels: Int
    }

    func body(content: Content) -> some View {
        content
            .original(of: key, covered ? nil : .visible, into: $file)
            .task(id: Request(file: file, pixels: pixels)) {
                guard let file else { return image = nil }
                let decoded = await AttachmentLooks.decode(file, pixels: pixels)
                guard !Task.isCancelled else { return }
                withAnimation(Motion.fade) { image = decoded }
            }
            .debugSettling(file != nil && image == nil)
    }
}

/// 同一个画面的两层：小图垫在下面，清楚的那张在原位淡进来。两层照同一个比例排，变清晰时不移位；有透明的不垫着，不然边上透出模糊的一圈。
struct Sharpening: View {
    let thumb: CGImage?
    let sharp: CGImage?
    let aspect: CGFloat?
    let mode: ContentMode

    var body: some View {
        ZStack {
            if let thumb, sharp == nil || thumb.isOpaque { layer(thumb) }
            if let sharp { layer(sharp) }
        }
    }

    private func layer(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(aspect, contentMode: mode).transition(.opacity)
    }
}

private extension CGImage {
    var isOpaque: Bool { [.none, .noneSkipFirst, .noneSkipLast].contains(alphaInfo) }
}

struct MediaMark: View {
    enum Size { case corner, page }

    let key: String
    let kind: PreviewKind?
    var size = Size.corner
    /// 旁边没有字说明的视频格子：图形后面写时长，上传时写几成
    var worded = false
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    /// 还没登记、没有小图的（输入框里的），从文件里读
    @State private var duration: String?

    var body: some View {
        let transfer = services.syncing.fileTransfers[key]
        ZStack {
            if let icon = icon(transfer) {
                HStack(spacing: 0) {
                    Image(icon).font(glyph)
                        .contentTransition(.opacity)
                        .padding(padding)
                        .overlay {
                            if let fraction = fraction(transfer) {
                                Circle().inset(by: 2.5).trim(from: 0, to: max(fraction, Self.started))
                                    .stroke(palette.onMedia, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                    .transition(.opacity)
                            }
                        }
                    if speaks, let words = words(transfer) {
                        Text(verbatim: words).font(Typography.caption).padding(.trailing, Spacing.item)
                    }
                }
                .foregroundStyle(palette.onMedia)
                .background(palette.mediaScrim, in: .capsule)
                .transition(.opacity)
            }
        }
        .animation(Motion.fade, value: transfer)
        .task(id: key) {
            guard worded, services.thumbs[key] == nil, let file = services.store.files.fileURL(for: key) else { return }
            duration = await DeliverableLooks.duration(file)
        }
    }

    private var cleaned: Bool { services.syncing.fileTransfers[key] == .failed(.cleaned) }
    /// 清理掉的，图的格子也写出来：里面再没有别的能说明它
    private var speaks: Bool { worded || cleaned && size == .corner }
    private var glyph: Font { speaks ? Glyph.mark : size == .corner ? Glyph.small : Glyph.large }
    private var padding: CGFloat { speaks ? Spacing.glyph : size == .corner ? Spacing.item : Spacing.block }

    private func fraction(_ transfer: FileTransfer?) -> Double? {
        switch transfer {
        case .downloading(let fraction): fraction
        case .uploading(let fraction): worded ? fraction : nil
        default: nil
        }
    }

    private func words(_ transfer: FileTransfer?) -> String? {
        if cleaned { return FileStatus.trouble(key, services.syncing) }
        if case .uploading(let fraction) = transfer { return fraction.formatted(.percent.precision(.fractionLength(0))) }
        return services.thumbs[key]?.milliseconds.flatMap { DeliverableLooks.clock(Double($0) / 1000) } ?? duration
    }

    private static let started = 0.04

    private func icon(_ transfer: FileTransfer?) -> Icon? {
        switch transfer {
        case .waiting where services.syncing.fileWait != .turn: .syncOff
        case .waiting, .downloading: kind == .video ? .play : .toLatest
        case .failed(.cleaned): .gone
        case .failed: .retry
        case .uploading, nil: kind == .video && size == .corner ? .play : nil
        }
    }
}
