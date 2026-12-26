import CueStore
import SwiftUI

/// 一条会话走过的时间：左头是开工，右头是"此刻"（停下的停在它停下的那一刻），越长跑得越久。
nonisolated struct Trail: Equatable {
    enum Kind: Hashable {
        /// 在跑：越近此刻越亮，头是实的一颗
        case running
        /// 在跑却没了动静，或停着没人等：整道暗的，头是空心的一圈
        case dim
        /// 停下等你：开工到停下是走过的，停下到此刻换成它等你的颜色；头另是一颗球（`StatePlanet`）
        case waiting
        /// 做完的：停在做完那一刻
        case made
    }

    let kind: Kind
    let began: Date
    /// 什么时候停下的；还在走的没有
    var ended: Date?

    /// 这一轮的：开工到停下（`turnStartedAt` 只有这一轮的，在跑的读 `busySince`，与行尾写的多久是同一刻）。
    init(_ session: SessionState, shown: SessionShown, waits: Bool) {
        let stopped = !shown.agentBusy || shown.status == .asking
        began = session.busySince ?? (stopped ? session.turnStartedAt : shown.clock?.since) ?? session.stateSince
        ended = stopped ? session.stateSince : nil
        kind = waits ? .waiting : shown.isRunning && shown.quietSince == nil ? .running : .dim
    }

    init?(made task: Card) {
        guard let done = task.completedAt else { return nil }
        (kind, began, ended) = (.made, task.startedAt ?? done, done)
    }
}

/// 离此刻多久画在离"此刻"多远：几分钟与几小时都要看得出长短，所以按对数排；超过 `span` 的都到头。
nonisolated struct TrailScale: Equatable {
    /// 这一截多宽（点）
    let length: CGFloat

    private static let near: TimeInterval = 6 * 60
    private static let span: TimeInterval = 9 * 3600

    func reach(_ ago: TimeInterval) -> CGFloat {
        length * CGFloat(log(1 + min(max(ago, 0), Self.span) / Self.near) / log(1 + Self.span / Self.near))
    }

    /// `reach` 反过来：离"此刻"这么远的是多久以前
    func ago(_ reach: CGFloat) -> TimeInterval { (pow(1 + Self.span / Self.near, Double(reach / length)) - 1) * Self.near }
}

/// 画成多少格：同一幅就不重画，时间走着也只在挪过一格的那一刻才换一幅。横着的格从左数，"此刻"是第 `now` 格的左沿。
private nonisolated struct TrailPicture: Equatable {
    let kind: Trail.Kind
    let now: Int
    let began: Int
    let ended: Int
    /// 头的半径；等你的是给那颗球让出的一截
    let head: Double

    /// 图上下、右边在头外面再留一格，给描的那圈边
    var columns: Int { now + Int(head.rounded(.up)) + 1 }
    static func rows(_ head: CGFloat) -> Int { 2 * (Int((head / DotField.cell / 2).rounded(.up)) + 1) + 1 }

    init(_ trail: Trail, on metrics: BoardMetrics, at date: Date) {
        let scale = metrics.scale
        kind = trail.kind
        now = Int(scale.length / DotField.cell)
        began = now - Self.cells(trail.began, scale, date)
        ended = now - (trail.ended.map { Self.cells($0, scale, date) } ?? 0)
        head = Double((trail.kind == .waiting ? metrics.planet : metrics.head) / DotField.cell / 2)
    }

    private static func cells(_ date: Date, _ scale: TrailScale, _ now: Date) -> Int { Int(scale.reach(now.timeIntervalSince(date)) / DotField.cell) }

    /// 哪一刻会挪过一格；到了头的不再动
    static func next(_ trail: Trail, on scale: TrailScale, after now: Date) -> Date? {
        [trail.began, trail.ended].compactMap(\.self).compactMap { date in
            let reach = CGFloat(cells(date, scale, now) + 1) * DotField.cell
            return reach < scale.length ? date.addingTimeInterval(scale.ago(reach) + 0.5) : nil
        }.min()
    }

    /// 这一格画什么：走过的（`walked`）、等着你的（`waited`）各从尾到头分几档颜色、每档两种浓淡，外面一圈边
    enum Ink {
        static let shades = 8
        static let levels: [Float] = [0.5, 1]
        static var ramp: Int { shades * levels.count }
        static var edge: Int { 2 * ramp }
    }

    /// 一行接一行，每一格画什么
    func inks(rows: Int) -> [Int?] {
        let lit = (0..<rows * columns).map { lit($0 % columns, $0 / columns, rows: rows) }
        // 沿亮的那一段描一圈这段天自己的深色（同写在天上的字，`SkyWritten`）：平时看不出，压到云上还认得出一道
        func bright(_ x: Int, _ y: Int) -> Bool { (0..<columns).contains(x) && (0..<rows).contains(y) && lit[y * columns + x].map { $0 % Ink.ramp >= Ink.ramp / 3 } ?? false }
        return lit.indices.map { cell in
            let x = cell % columns, y = cell / columns
            return lit[cell] ?? (bright(x + 1, y) || bright(x - 1, y) || bright(x, y + 1) || bright(x, y - 1) ? Ink.edge : nil)
        }
    }

    private func lit(_ x: Int, _ y: Int, rows: Int) -> Int? {
        let at = Double(x) + 0.5, off = abs(Double(y) - Double(rows - 1) / 2), began = Double(began), ended = Double(ended), now = Double(now)
        let out = hypot(at - now, off)
        switch kind {
        case .running:
            if out <= head { return Ink.ramp - 1 }
            return at < now ? streak(x, y, off, from: began, to: now, thick: head * 0.86) : nil
        case .dim:
            if ended == now, out <= head { return out > head - 1.3 ? 1 : nil }
            return at < ended ? streak(x, y, off, from: began, to: ended, thick: head * 0.56).map { $0 % Ink.levels.count } : nil
        case .made:
            return at < ended ? streak(x, y, off, from: began, to: ended, thick: head * 0.6, tip: ended - at) : nil
        case .waiting:
            if at < ended { return streak(x, y, off, from: began, to: ended, thick: 1.8) }
            let rim = now - head + 1
            return at < rim ? streak(x, y, off, from: ended, to: rim, thick: 3, least: 0.5).map { $0 + Ink.ramp } : nil
        }
    }

    /// 尾巴尖而淡、越近头越粗越亮，边上散成一粒粒。`tip` 是离末尾还有几格（没有头的，末尾是圆的）。
    private func streak(_ x: Int, _ y: Int, _ off: Double, from: Double, to: Double, thick: Double, least: Double = 0.34, tip: Double? = nil) -> Int? {
        let along = (Double(x) + 0.5 - from) / max(to - from, 1), half = 0.5 + (thick - 0.5) * pow(max(along, 0), 1.1)
        guard along >= 0, off <= half else { return nil }
        if let tip, tip < thick { return hypot(thick - tip, off) <= thick ? Ink.ramp - 1 : nil }
        let level = DotField.level(least + (1 - least) * 1.1 * pow(along, 1.4) * (1 - 0.5 * pow(off / half, 2)), x, y)
        return level > 0 ? Int((pow(along, 1.3) * Double(Ink.shades - 1)).rounded()) * Ink.levels.count + level - 1 : nil
    }
}

/// 一道航迹，画好的一张图，不动；左沿是写得下的最久以前，"此刻"在离左沿 `scale.length` 处。
private struct TrailImage: View {
    let trail: Trail
    /// 停下等你的那一截从哪一色到哪一色（`SessionShown.wake`）
    let wake: (tail: Color, head: Color)?
    @Environment(\.palette) private var palette
    @Environment(\.boardMetrics) private var metrics
    @Environment(\.displayScale) private var pixels

    var body: some View {
        Moments(next: { TrailPicture.next(trail, on: metrics.scale, after: $0) }) { now in
            let inks = palette.trail, walked = trail.kind == .made ? inks.made : inks.walked
            Drawn(
                picture: TrailPicture(trail, on: metrics, at: now), rows: TrailPicture.rows(metrics.head), pixels: Int(DotField.cell * pixels),
                walked: Ramp(walked), waited: Ramp(wake ?? walked), edge: inks.edge.resolve(in: EnvironmentValues())
            ).equatable()
        }
    }

    /// 从尾到头的一段颜色
    private struct Ramp: Equatable {
        let tail: Color.Resolved, head: Color.Resolved

        init(_ ends: (tail: Color, head: Color)) {
            let environment = EnvironmentValues()
            (tail, head) = (ends.tail.resolve(in: environment), ends.head.resolve(in: environment))
        }

        var inks: [UInt32] {
            (0..<TrailPicture.Ink.shades).flatMap { shade in
                let color = tail.mixed(with: head, by: Float(shade) / Float(TrailPicture.Ink.shades - 1))
                return TrailPicture.Ink.levels.map { DotField.ink(color, $0) }
            }
        }
    }

    private struct Drawn: View, Equatable {
        let picture: TrailPicture
        let rows: Int
        let pixels: Int
        let walked: Ramp
        let waited: Ramp
        let edge: Color.Resolved

        var body: some View {
            let cells = picture.inks(rows: rows), columns = picture.columns
            Image(decorative: DotField.paint(columns: columns, rows: rows, pixels: pixels, inks: walked.inks + waited.inks + [DotField.ink(edge)]) { cells[$1 * columns + $0] },
                  scale: CGFloat(pixels) / DotField.cell).interpolation(.none)
        }
    }
}

extension View {
    /// 一行左边挂着它的航迹：在字的外面、不占排版、不接点按，跟着行走。
    func trailed(_ shown: SessionShown, _ trail: Trail) -> some View { modifier(Trailed(shown: shown, trail: trail)) }

    func trailed(made task: Card) -> some View { modifier(Trailed(shown: nil, trail: Trail(made: task))) }
}

private struct Trailed: ViewModifier {
    let shown: SessionShown?
    let trail: Trail?
    @Environment(\.boardMetrics) private var metrics

    func body(content: Content) -> some View {
        content.overlay(alignment: .leading) {
            if let trail {
                TrailImage(trail: trail, wake: shown?.wake)
                    .overlay(alignment: .leading) { if trail.kind == .running, Motion.loops { TrailLight(trail: trail).frame(width: metrics.scale.length) } }
                    .overlay(alignment: .leading) { if trail.kind == .waiting, let shown { StatePlanet(shown: shown, side: metrics.planet).fixedSize().frame(width: 0).offset(x: metrics.scale.length) } }
                    .fixedSize()
                    .offset(x: metrics.now - metrics.lead - metrics.scale.length)
                    .allowsHitTesting(false).readerHidden(true)
            }
        }
    }
}

/// 在跑的那道光：沿着尾巴往头上走，走进头里（`LoopLayer.Kind.stream`）。没动静的没有。
private struct TrailLight: View {
    let trail: Trail
    @Environment(\.palette) private var palette
    @Environment(\.boardMetrics) private var metrics

    var body: some View {
        let scale = metrics.scale
        Moments(next: { TrailPicture.next(trail, on: scale, after: $0) }) { now in
            LoopLayer(kind: .stream(from: scale.length - scale.reach(now.timeIntervalSince(trail.began))), color: palette.trail.walked.head)
        }
    }
}
