import SwiftUI

struct WideMetrics {
    static let session: CGFloat = 390
    #if os(macOS)
    static let cue: CGFloat = 388
    #else
    static let cue: CGFloat = 400
    #endif

    static let previewWidth = LivePreview.phoneWidth + 2 * Spacing.page

    enum Kind: Hashable, Codable {
        case page, session, preview, card

        var narrowest: CGFloat { self == .preview ? WideMetrics.previewWidth : WideMetrics.session }
        var weight: CGFloat { self == .preview ? 1.5 : 1 }
    }

    /// 排版与滑动认的"同一块"：页换了一页仍是那一块（原地换，不滑不淡），会话、灵感各认各的。
    enum Piece: Hashable {
        case page, session(UUID), card(UUID), preview

        init(_ pane: WideNavigation.Pane) {
            switch pane {
            case .page: self = .page
            case .session(let route): self = .session(route.id)
            case .card(let id): self = .card(id)
            case .preview: self = .preview
            }
        }

        var kind: Kind {
            switch self {
            case .page: .page
            case .session: .session
            case .card: .card
            case .preview: .preview
            }
        }
    }

    struct Shares: Equatable, Codable {
        private var stored: [[Kind]: [CGFloat]] = [:]

        func fractions(_ kinds: [Kind]) -> [CGFloat] {
            if let kept = stored[kinds] { return kept }
            let total = kinds.map(\.weight).reduce(0, +)
            return kinds.map { $0.weight / total }
        }

        mutating func set(_ fractions: [CGFloat]?, for kinds: [Kind]) { stored[kinds] = fractions }
    }

    let rail: CGFloat
    let railFits: Bool
    /// 几块离窗口的上沿、下沿与右沿多远。会话条在时它们是浮在天上的纸，四周露一圈天；会话条收起时铺到窗边：红绿灯与开合钮落在最左那块上，
    /// 同它的栏头是一条线（浮着时栏头随纸往下让了这一截，红绿灯的高由系统定、挪不动）。
    let margin: CGFloat
    let main: CGFloat
    let cue: CGFloat
    /// 看得见的几块，从左到右（窗口窄时最右的藏起，至少一块）。
    let order: [Piece]
    let widths: [CGFloat]
    let fill: Bool
    /// 这一排是看板：它没有自己的纸，直接待在天上，上下铺到窗口边（`BoardPage`、`WideSky`）。它自己一排，不同别的并排（`Pane.standsAlone`）。
    let onSky: Bool
    let cueFits: Bool
    let room: Int

    /// 主区：会话条右沿到 Cue 栏左沿。新会话、新任务这类长开的输入卡在这里居中、离顶 `inputTop`，两端同一处，不压到两栏上。
    var mainInsets: EdgeInsets { EdgeInsets(top: 0, leading: rail, bottom: 0, trailing: cue) }
    static let inputTop: CGFloat = 0.22
    /// 露在纸与纸、纸与窗边之间的那一道天
    static let gap = Spacing.item

    /// 会话条收起、又没有纸盖住它
    var railAway: Bool { onSky && rail == 0 }

    var kinds: [Kind] { order.map(\.kind) }
    var split: Bool { order.count > 1 }
    func narrowest(_ index: Int) -> CGFloat { order[index].kind.narrowest }

    func origin(_ index: Int) -> CGFloat {
        guard index < widths.count else { return window }
        guard index > 0 else { return rail }
        if fill { return order[index] == .preview ? 0 : window }
        return rail + widths.prefix(index).reduce(0, +) + Self.gap * CGFloat(index)
    }

    func width(_ index: Int) -> CGFloat {
        guard index < widths.count else { return (main / 2).rounded() }
        return fill && index > 0 ? window : widths[index]
    }

    /// 第 `index` 块左右两边的角圆不圆：挨着天的那边圆，贴着窗边的那边由窗口自己裁。
    func rounds(_ index: Int) -> (leading: Bool, trailing: Bool) {
        guard !fill, !onSky else { return (false, false) }
        return (margin > 0 || index > 0, margin > 0 || index < widths.count - 1 || cue > 0)
    }

    struct Shape: Equatable {
        let rail: CGFloat
        let cue: CGFloat
        var panes = 1
        var fill = false
        var order: [Piece] = []
    }

    var shape: Shape { Shape(rail: rail, cue: cue, panes: widths.count, fill: fill, order: order) }

    var spans: [Piece: Span] {
        Dictionary(order.indices.map { (order[$0], Span(origin: origin($0), width: width($0))) }) { first, _ in first }
    }

    struct Span: Equatable {
        let origin: CGFloat
        let width: CGFloat
    }

    struct Fits: Equatable {
        let rail: Bool
        let cue: Bool
        let width: CGFloat
    }

    let window: CGFloat
    var fits: Fits { Fits(rail: railFits, cue: cueFits, width: window) }

    init(width: CGFloat, workspace: Workspace, navigation: WideNavigation? = nil) {
        window = width
        let panes = navigation?.panes ?? workspace.panes
        onSky = panes == [.page(.progress)]
        let wanted = panes.map(Piece.init)
        var shown = max(1, wanted.count)
        while shown > 1, wanted.prefix(shown).map(\.kind.narrowest).reduce(0, +) + Self.gap * CGFloat(shown - 1) > width { shown -= 1 }
        order = wanted.isEmpty ? [.page] : Array(wanted.prefix(shown))
        let kinds = order.map(\.kind)
        fill = kinds.contains(.preview) && workspace.liveFill != nil
        let narrowest = kinds.map(\.narrowest).reduce(0, +)
        railFits = width >= Self.railThreshold(kinds)
        rail = workspace.sidebarOpen && railFits && !fill ? Chrome.rail : 0
        margin = rail > 0 ? Self.gap : 0
        cueFits = shown == 1 && width >= rail + margin + narrowest + Self.cue
        cue = workspace.services.settings.cueOpen && cueFits ? Self.cue : 0
        let gaps = Self.gap * CGFloat(shown - 1)
        main = max(0, width - rail - (cue > 0 ? cue : margin) - gaps)
        widths = Self.widths(main: main, kinds: kinds, fractions: workspace.paneShares.fractions(kinds))
        let spare = max(0, width - narrowest - gaps)
        room = min(WideNavigation.maxPanes, shown + Int(spare / (Self.session + Self.gap)))
    }

    static func widths(main: CGFloat, kinds: [Kind], fractions: [CGFloat]) -> [CGFloat] {
        let narrowest = kinds.map(\.narrowest)
        var widths = zip(fractions, narrowest).map { max($1, ($0 * main).rounded()) }
        var excess = widths.reduce(0, +) - main
        for index in widths.indices.reversed() where excess > 0 {
            let give = min(excess, widths[index] - narrowest[index])
            widths[index] -= give
            excess -= give
        }
        for index in widths.indices.dropFirst().reversed() where excess > 0 {
            let give = min(excess, widths[index])
            widths[index] -= give
            excess -= give
        }
        widths[widths.count - 1] += max(0, main - widths.reduce(0, +))
        return widths
    }

    /// 这几块都摆得下、会话条也放得下的最窄窗口。
    static func railThreshold(_ kinds: [Kind]) -> CGFloat { Chrome.rail + kinds.map { $0.narrowest + gap }.reduce(0, +) }

    static func railThreshold(of panes: [WideNavigation.Pane]) -> CGFloat { railThreshold(panes.map { Piece($0).kind }) }
}

extension View {
    func reportsWideFits(_ sizes: WideMetrics, to workspace: Workspace) -> some View {
        onChange(of: sizes.fits, initial: true) { _, fits in workspace.fit(fits) }
    }
}

extension View {
    func reachesWindowBottom() -> some View { ignoresSafeArea(.container, edges: .bottom) }
}
