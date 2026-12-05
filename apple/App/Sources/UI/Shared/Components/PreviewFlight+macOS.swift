#if os(macOS)
import AppKit
import CueStore
import SwiftUI
import WebKit

/// 飞的那一层是共用的 `Flight`（定长的 `Motion.glide`，渲染端插值）；飞完那张画面淡掉（`Motion.fade`）。
/// 飞的这段内容藏着（`landed`），同一张图不会在两处同时出现：不用盖一层幕布——浮层淡入淡出时 SwiftUI 按层各自改透明度，半透明的幕布盖不住半透明的内容。
/// 缩略图与全屏页不是同一张画面的三种（`PreviewThumbnail`）：
/// - 网页飞的是缩略图那张快照，按 `PreviewContent.page` 排的首屏：全屏页有那么大时与真网页同一种排法；窗口小、全屏页排不到那么大时两种排法对不上，
///   同样大小打开过的飞真网页上次画好的那一屏（`PreviewPageShots`）。落地后快照停着，等真网页载完、画上第一帧（`pagePainted`）才露出网页、快照淡掉。
/// - Markdown 与改动（缩略图是一页 360 宽的首屏，全屏页按栏宽重排）：纸长成整个内容区、字照原大小落在正文开头（`PreviewPlace.frame`），飞过半程起淡成真内容。
/// 关的时候都倒着来：缩略图在全屏页那么大的地方淡出来、缩回去，内容随浮层淡出。
/// 缩略图（`previewSource`）在这里登记：画面在它的图层里、几十上百张一屏，只登记一个不占地方的平台视图，飞的那一下才取框，不给每张挂几何读数。
@MainActor final class PreviewFlight {
    struct Source {
        weak var view: NSView?
        let image: () async -> CGImage?
        let aspect: CGFloat?
        let radius: CGFloat
        let crop: PreviewCrop
    }

    private var sources: [PreviewZoomKey: Source] = [:]
    private var painted = false
    private var paintWaiter: CheckedContinuation<Void, Never>?
    private var trip = 0
    private var shows: [UUID: WeakShowing] = [:]
    private let pageShots = PreviewPageShots()
    weak var stage: Stage.Mark?

    func register(_ key: PreviewZoomKey, _ source: Source) { sources[key] = source }

    func unregister(_ key: PreviewZoomKey, view: NSView) {
        if sources[key]?.view === view { sources[key] = nil }
    }

    private func source(_ key: PreviewZoomKey, in window: NSWindow) -> (Source, CGRect)? {
        guard let source = sources[key], let view = source.view, view.window === window, !view.visibleRect.isEmpty else { return nil }
        return (source, view.convert(view.bounds, to: nil))
    }

    func depart(to stage: Stage.Mark) {
        painted = false
        trip += 1
        let trip = trip
        guard let window = stage.window, !stage.reduceMotion,
              let (source, from) = source(stage.key, in: window)
        else { return stage.landed(true) }
        let shot = stage.shotKey.flatMap { pageShots.shot($0) }
        let area = stage.place.area
        Task {
            guard let thumbnail = await source.image(), stage.window === window else { return stage.landed(true) }
            let image: Any = shot?.image ?? thumbnail
            let to = stage.place.cornered(shot.map { FlightFrame(rect: $0.rect(in: area)) }
                ?? stage.place.frame(of: thumbnail, aspect: source.aspect, crop: source.alignment))
            guard let flight = await Flight(image, from: source.frame(from, showing: image), to: to, in: window)
            else { return stage.landed(true) }
            let kind = stage.kind.thumbnail
            try? await Task.sleep(for: .seconds(kind == .page ? Motion.Glide.duration / 2 : Motion.Glide.duration))
            guard trip == self.trip else { return flight.remove() }
            switch kind {
            case .picture:
                stage.landed(true)
                flight.dissolve()
            case .page:
                stage.landed(true)
                flight.dissolve(over: Motion.Glide.duration / 2)
            case .screen:
                if stage.page != nil { await painted(within: Self.paintLimit) }
                guard trip == self.trip else { return flight.remove() }
                stage.landed(true)
                await NextFrame.drawn()
                flight.dissolve()
            }
        }
    }

    func pagePainted(_ view: WKWebView? = nil) {
        painted = true
        paintWaiter?.resume()
        paintWaiter = nil
        guard let view, let stage, let key = stage.shotKey else { return }
        let area = stage.place.area
        Task { await pageShots.keep(view, area: area, as: key) }
    }

    private func painted(within limit: Duration) async {
        guard !painted else { return }
        let giveUp = Task {
            guard (try? await Task.sleep(for: limit)) != nil else { return }
            pagePainted()
        }
        await withCheckedContinuation { paintWaiter = $0 }
        giveUp.cancel()
    }

    private static let paintLimit = Duration.seconds(1.5)

    func land() {
        trip += 1
        pagePainted()
        guard let stage, let window = stage.window, !stage.reduceMotion,
              let (source, to) = source(stage.key, in: window) else { return }
        let shown = shows[stage.key.preview]?.value?.shown(in: window) ?? .opened
        let place = stage.place
        Task {
            let start: (Any, FlightFrame)
            switch shown {
            case .picture(let contents, let frame): start = (contents, frame)
            case .opened:
                guard let image = await source.image() else { return }
                start = (image, place.frame(of: image, aspect: source.aspect, crop: source.alignment))
            }
            let reflows = stage.kind.thumbnail != .picture
            guard let flight = await Flight(
                start.0, from: place.cornered(start.1), to: source.frame(to, showing: start.0), in: window, appearing: reflows ? Motion.Fade.duration : nil)
            else { return }
            if !reflows { stage.landed(false) }
            try? await Task.sleep(for: .seconds(Motion.Glide.duration))
            flight.dissolve()
        }
    }

    func showing(_ preview: UUID, _ view: some PreviewShowing) { shows[preview] = WeakShowing(value: view) }
}

@MainActor protocol PreviewShowing: AnyObject {
    func shown(in window: NSWindow) -> PreviewShown
}

private struct WeakShowing {
    weak var value: (any PreviewShowing)?
}

extension EnvironmentValues {
    @Entry var previewFlight: PreviewFlight?
}

extension PreviewFlight.Source {
    var alignment: Alignment {
        if case .aligned(let alignment) = crop { alignment } else { .center }
    }

    func frame(_ rect: CGRect, showing contents: Any) async -> FlightFrame {
        guard case .detail = crop else { return FlightFrame(filling: rect, radius: radius, with: contents, crop: alignment) }
        let whole: CGImage? = if contents is IOSurface { await image() } else { (contents as! CGImage) }
        guard let whole, whole.width > 0, whole.height > 0 else { return FlightFrame(filling: rect, radius: radius, with: contents, crop: .center) }
        let region = await DeliverableLooks.detailRegion(whole, aspect: rect.width / max(rect.height, 1))
        let width = CGFloat(whole.width), height = CGFloat(whole.height)
        return FlightFrame(rect: rect, radius: radius, shown: CGRect(
            x: region.minX / width, y: 1 - region.maxY / height, width: region.width / width, height: region.height / height))
    }
}

private extension Flight {
    /// 预览的一趟：纸色两头一样（Markdown 与改动长成整页的纸，从缩略图起就是那张纸）。
    convenience init?(_ contents: Any, from: FlightFrame, to: FlightFrame, in window: NSWindow, appearing: TimeInterval? = nil) {
        guard let root = FlightAnchor.rootLayer(of: window) else { return nil }
        var from = from
        from.paper = to.paper ?? from.paper
        self.init(contents, scale: window.backingScaleFactor, at: from, in: root)
        move(to: to, appearing: appearing)
    }
}

enum PreviewShown {
    case opened
    case picture(Any, FlightFrame)
}
#endif
