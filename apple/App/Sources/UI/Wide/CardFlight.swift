import CueStore
import SwiftUI

/// 宽屏点开一条灵感：墙上那张卡长成盖在页上的编辑器（`CardCover`）；关上时卡还在屏上就缩回那张卡。
/// 只有点墙上那张卡打开时才长出来（`launch`）；从别处打开（搜索结果、Cue 里的链接）、卡不在屏上（滚走了）或减弱动态效果时不飞，
/// 盖层照旧原地淡入淡出：墙上恰好露着那张卡也不从它飞，动的起点不在人点的地方。
/// 飞的是纸（`Flight`）：一张纸原样盖住卡（与卡一样的纸色、细边、圆角和卡面，不淡入：淡入时底下的卡透上来，与刚起步的纸上那份叠成两份），
/// 框从卡长成盖层、便签色换成桌面色、细边收掉；框从卡长到盖层的一路都罩着卡。纸上一路有字：卡这头是卡面
/// （同一个视图用 `ImageRenderer` 另画的一张），盖层那头是编辑器挂上后的第一屏（屏外另建一个同样的文本视图画的，`IdeaPane.firstScreen`），
/// 两份按字的起点对齐着走，中段走的那份先淡掉、来的那份后淡出来（`Motion.Glide.turnOut`、`turnIn`）；
/// 渲染端报飞完后编辑器在盖层里原样出现，与纸上那张逐像素一样，纸淡掉。
/// 关上倒过来：纸上是编辑器此刻露出的那一块（`IdeaPane` 挂上后登记的 `editor`），就在正文那一块上不淡入地出现（与底下逐像素一样，
/// 底下的正文同一帧撤掉，`CardCover`），缩回卡上，路上换成卡面，落定后淡掉、卡露出来。
/// 卡一直在原处，被纸盖着，不先消失再出现。截不了屏上的：Mac 上 SwiftUI 画的内容 `cacheDisplay` 与图层自绘都是空白（实测），所以都另画一张；
/// 编辑器的栏头与底下那排是 SwiftUI 画的，不在纸上，随纸淡掉淡出来。
/// 飞到一半改主意（关上、再点开、点另一张）从屏上此刻的样子接着飞。
final class CardFlight {
    private var sources: [UUID: Source] = [:]
    fileprivate weak var cover: CoverMark.Mark?
    private var editors: [UUID: () -> (face: FlightFace, page: CGRect)?] = [:]
    private var trips: [UUID: Trip] = [:]
    private var sequence = 0
    private var launched: (card: UUID, at: ContinuousClock.Instant)?

    fileprivate struct Source {
        weak var mark: FlightAnchor?
        let card: Card
        let paper: CGColor
        let edge: CGColor
        let face: @MainActor (CGSize) -> FlightFace?
    }

    /// 纸上两份内容各多大、字从哪起：卡面跟卡一样大；编辑器那份在盖层那头的框（窗口坐标）。没画出来的那份纸上空着。
    private struct Faces {
        var card: FlightFace?
        var editor: (page: CGRect, text: CGPoint)?
    }

    private struct Trip {
        let flight: Flight
        let id: Int
        let home: Bool
        let faces: Faces
        /// 渲染端报这一趟飞完（或被下一趟换下）。
        let done: Task<Void, Never>
    }

    fileprivate func register(_ card: UUID, _ source: Source) { sources[card] = source }

    fileprivate func unregister(_ card: UUID, mark: FlightAnchor) {
        if sources[card]?.mark === mark { sources[card] = nil }
    }

    /// 盖着的编辑器挂好了：关上时纸上带着它此刻露出的那一块飞回去。
    func opened(_ card: UUID, editor: @escaping () -> (face: FlightFace, page: CGRect)?) { editors[card] = editor }

    /// 人点了墙上这张卡（卡自己的点按动作里报）：接着打开的盖层从它长出来。盖层挂上要等一两帧，过了 `launchWindow` 还没打开的不算
    /// （这张已在旁边并排开着，点了只是不动）。
    func launch(_ card: UUID) { launched = (card, .now) }

    private static let launchWindow = Duration.seconds(1)

    /// 飞向盖层；不飞（`flies` 为假：减弱动态效果）、不是点墙上的卡打开的、卡不在屏上时 false，盖层照旧淡入。
    /// 编辑器那一屏起飞后下一帧才画：屏外建一个文本视图要几毫秒，不压在起飞那一帧上；它到这一趟中段才露出来。
    func depart(_ card: UUID, flies: Bool) -> Bool {
        let tapped = launched.map { $0.card == card && $0.at.duration(to: .now) < Self.launchWindow } ?? false
        launched = nil
        // 盖层一次只盖一张：换下的那张正飞来的话飞回去
        for (other, trip) in trips where other != card && !trip.home { _ = home(other, flies: flies) }
        guard flies, let (root, cover, to) = coverFrame() else { return false }
        if let trip = trips[card] {
            go(card, trip.flight, home: false, to: Self.cover(to, cover.paper, trip.faces), faces: trip.faces)
            return true
        }
        guard tapped, let (source, from) = sourceFrame(card, in: root), let window = cover.window else { return false }
        let screen = cover.firstScreen(source.card, to, window)
        let faces = Faces(card: source.face(from.size), editor: screen.map { ($0.page, $0.text) })
        let flight = Flight(faces.card?.image, scale: faces.card?.scale ?? 1, at: Self.card(from, source, faces), in: root)
        go(card, flight, home: false, to: Self.cover(to, cover.paper, faces), faces: faces, appearing: faces.card == nil)
        if let draw = screen?.draw {
            Task {
                await NextFrame.wait()
                if let face = draw() { flight.load(second: face.image, scale: face.scale) }
            }
        }
        return true
    }

    /// 等飞到盖层；中途改成飞回去、盖层撤了时 false。
    func arrived(_ card: UUID) async -> Bool {
        while let trip = trips[card], !trip.home {
            await trip.done.value
            if trips[card]?.id == trip.id { return true }
        }
        return false
    }

    /// 编辑器已在盖层里原样出现：纸淡掉。还在飞回别的卡的纸当场撤掉：它们的卡这时已在盖层底下，纸也正被这张后起飞、不透明的纸压着，不画到编辑器上面。
    func land(_ card: UUID) {
        guard let trip = trips[card], !trip.home else { return }
        trips[card] = nil
        trip.flight.dissolve()
        for (other, homing) in trips where homing.home {
            trips[other] = nil
            homing.flight.remove()
        }
    }

    /// 关上：卡还在屏上就缩回去，返回落定、纸淡掉的那一刻；不飞时 nil，正飞着的纸原地淡掉。
    /// 盖层露着时纸从正文那一块原样接过去：盖层里的正文要在这一帧撤掉，留着的话它淡掉时与飞走的纸叠成两份。
    func home(_ card: UUID, flies: Bool) -> Task<Void, Never>? {
        let editor = editors.removeValue(forKey: card)
        guard flies, let (root, cover, from) = coverFrame(), let (source, to) = sourceFrame(card, in: root) else {
            trips.removeValue(forKey: card)?.flight.dissolve()
            return nil
        }
        let trip: Trip
        if let flying = trips[card] {
            trip = go(card, flying.flight, home: true, to: Self.card(to, source, flying.faces), faces: flying.faces)
        } else {
            let shown = editor?()
            let faces = Faces(card: source.face(to.size), editor: shown.map { ($0.page, $0.face.text) })
            let flight = Flight(faces.card?.image, scale: faces.card?.scale ?? 1, at: Self.cover(shown?.page ?? from, cover.paper, faces), in: root)
            if let shown { flight.load(second: shown.face.image, scale: shown.face.scale) }
            trip = go(card, flight, home: true, to: Self.card(to, source, faces), faces: faces, appearing: shown == nil)
        }
        return Task {
            await trip.done.value
            guard trips[card]?.id == trip.id else { return }
            trips[card] = nil
            trip.flight.dissolve()
        }
    }

    @discardableResult private func go(_ card: UUID, _ flight: Flight, home: Bool, to frame: FlightFrame, faces: Faces, appearing: Bool = true) -> Trip {
        sequence += 1
        let (arrival, arrived) = AsyncStream<Void>.makeStream()
        flight.move(to: frame, appearing: appearing ? Motion.Fade.duration : nil) { arrived.finish() }
        let trip = Trip(flight: flight, id: sequence, home: home, faces: faces, done: Task { for await _ in arrival {} })
        trips[card] = trip
        return trip
    }

    private func coverFrame() -> (CALayer, CoverMark.Mark, CGRect)? {
        guard let cover, let window = cover.window, let root = FlightAnchor.rootLayer(of: window), let rect = cover.frame(in: root) else { return nil }
        return (root, cover, rect)
    }

    private func sourceFrame(_ card: UUID, in root: CALayer) -> (Source, CGRect)? {
        guard let source = sources[card], let rect = source.mark?.frame(in: root) else { return nil }
        return (source, rect)
    }

    /// 卡那一头：卡面铺满卡；编辑器那份的字对着卡上的字（这一头看不见，换手时两份的字在同一处）。
    private static func card(_ rect: CGRect, _ source: Source, _ faces: Faces) -> FlightFrame {
        var frame = FlightFrame(rect: rect, paper: source.paper, edge: source.edge, radius: Radius.card)
        if let editor = faces.editor {
            frame.second = place(editor.page.size, text: editor.text, at: textPoint(rect, IdeaTileFace.text))
        }
        return frame
    }

    /// 盖层那一头：编辑器那份在它挂上后的地方；卡面的字对着编辑器的字。
    private static func cover(_ rect: CGRect, _ paper: CGColor?, _ faces: Faces) -> FlightFrame {
        var frame = FlightFrame(rect: rect, paper: paper, radius: Radius.sheet)
        guard let editor = faces.editor else { return frame }
        frame.second = editor.page
        frame.turned = true
        if let card = faces.card { frame.page = place(card.size, text: card.text, at: textPoint(editor.page, editor.text)) }
        return frame
    }

    /// 一份内容（框 `page`、字从 `text` 起）上的字在窗口里的哪一点；Mac 的窗口坐标原点在左下。
    private static func textPoint(_ page: CGRect, _ text: CGPoint) -> CGPoint {
        #if os(macOS)
        CGPoint(x: page.minX + text.x, y: page.maxY - text.y)
        #else
        CGPoint(x: page.minX + text.x, y: page.minY + text.y)
        #endif
    }

    /// 让一份内容（大小 `size`、字从 `text` 起）的字落在 `point`，它的框。
    private static func place(_ size: CGSize, text: CGPoint, at point: CGPoint) -> CGRect {
        #if os(macOS)
        CGRect(x: point.x - text.x, y: point.y + text.y - size.height, width: size.width, height: size.height)
        #else
        CGRect(x: point.x - text.x, y: point.y - text.y, width: size.width, height: size.height)
        #endif
    }
}

extension View {
    /// 墙上的一张卡：点开时编辑器从这里长出来，纸上带着 `face`（卡面，不带底）。
    func cardFlightSource(_ card: Card, face: some View) -> some View { modifier(CardFlightSpot(card: card, face: AnyView(face))) }

    /// 盖着的编辑器长到这里。挂在一直在的那一层上，不随每次打开新建：Mac 上每加一个平台视图，AppKit 都重算整窗的指针区域。
    func cardFlightCover() -> some View { modifier(CardFlightCover()) }
}

/// 只在宽屏挂：窄屏点开是系统的放大转场（`zoomSource`）。
private struct CardFlightSpot: ViewModifier {
    let card: Card
    let face: AnyView
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        if workspace.layout == .wide {
            content.background(SourceMark(flight: workspace.cardFlight, card: card, face: face))
        } else {
            content
        }
    }
}

private struct CardFlightCover: ViewModifier {
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View { content.background(CoverMark(workspace: workspace)) }
}

private struct SourceMark {
    let flight: CardFlight
    let card: Card
    let face: AnyView

    final class Mark: FlightAnchor {
        weak var flight: CardFlight?
        var card: UUID?
    }

    func update(_ mark: Mark, _ environment: EnvironmentValues) {
        if let old = mark.card, old != card.id { flight.unregister(old, mark: mark) }
        mark.card = card.id
        mark.flight = flight
        let palette = environment.palette
        flight.register(card.id, .init(
            mark: mark, card: card, paper: palette.note.resolve(in: environment).cgColor, edge: palette.hair.resolve(in: environment).cgColor,
            face: { [face, weak mark] size in mark.flatMap { Self.render(face, environment, size, in: $0) } }))
    }

    /// 卡面按卡此刻的环境与大小画一张图（不带底，纸色由纸自己出），像素密度跟着卡所在的窗口。
    @MainActor private static func render(_ face: AnyView, _ environment: EnvironmentValues, _ size: CGSize, in mark: Mark) -> FlightFace? {
        #if os(macOS)
        guard let scale = mark.window?.backingScaleFactor else { return nil }
        #else
        guard let scale = mark.window?.screen.scale else { return nil }
        #endif
        let renderer = ImageRenderer(content: face.environment(\.self, environment).frame(width: size.width, height: size.height))
        renderer.scale = scale
        return renderer.cgImage.map { FlightFace(image: $0, scale: scale, text: IdeaTileFace.text) }
    }

    static func dismantle(_ mark: Mark) {
        if let card = mark.card { mark.flight?.unregister(card, mark: mark) }
    }
}

/// 页那一块换到别处时，新的先进窗口、旧的后撤：进窗口时登记，撤的时候只清自己。
private struct CoverMark {
    let workspace: Workspace

    final class Mark: FlightAnchor {
        weak var flight: CardFlight?
        weak var workspace: Workspace?
        var paper: CGColor?
        var palette: Palette?

        /// 这张卡的编辑器挂在盖层上之后的第一屏（`IdeaPane.firstScreen`）；`cover` 是盖层在窗口里的框。
        func firstScreen(_ card: Card, _ cover: CGRect, _ window: PlatformWindow) -> (page: CGRect, text: CGPoint, draw: () -> FlightFace?)? {
            guard let workspace, let palette else { return nil }
            return IdeaPane.firstScreen(card, cover: cover, in: window, palette: palette, workspace: workspace)
        }

        #if os(iOS)
        override func didMoveToWindow() {
            super.didMoveToWindow()
            joined(window != nil)
        }
        #else
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            joined(window != nil)
        }
        #endif

        private func joined(_ joined: Bool) {
            if joined { flight?.cover = self } else if flight?.cover === self { flight?.cover = nil }
        }
    }

    func make() -> Mark {
        let mark = Mark()
        mark.flight = workspace.cardFlight
        mark.workspace = workspace
        return mark
    }

    func update(_ mark: Mark, _ environment: EnvironmentValues) {
        mark.palette = environment.palette
        mark.paper = environment.palette.desk.resolve(in: environment).cgColor
    }
}

#if os(iOS)
extension SourceMark: UIViewRepresentable {
    func makeUIView(context: Context) -> Mark { Mark() }
    func updateUIView(_ mark: Mark, context: Context) { update(mark, context.environment) }
    static func dismantleUIView(_ mark: Mark, coordinator: ()) { dismantle(mark) }
}

extension CoverMark: UIViewRepresentable {
    func makeUIView(context: Context) -> Mark { make() }
    func updateUIView(_ mark: Mark, context: Context) { update(mark, context.environment) }
}
#else
extension SourceMark: NSViewRepresentable {
    func makeNSView(context: Context) -> Mark { Mark() }
    func updateNSView(_ mark: Mark, context: Context) { update(mark, context.environment) }
    static func dismantleNSView(_ mark: Mark, coordinator: ()) { dismantle(mark) }
}

extension CoverMark: NSViewRepresentable {
    func makeNSView(context: Context) -> Mark { make() }
    func updateNSView(_ mark: Mark, context: Context) { update(mark, context.environment) }
}
#endif

