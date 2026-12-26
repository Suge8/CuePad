import SwiftUI

/// 出字：看着时新来的字按一个时钟一个个落下（`RevealClock`），落下后从一团玫红的网点浮起、聚成实心、冷却成墨（`RevealPainter`），
/// 末尾跟一根细笔尖：在说就亮着，等下一截时呼吸，说完淡掉。
/// 一句话从 Mac 上正在说、到落进过程或回答，是同一个时钟（`RevealLedger`）：交接时不重来，没显完的也不一下冒出来。
/// 打开会话、往上翻、离开期间到的直接显示；减弱动态效果时不出字（`MarkdownText`）。
nonisolated enum RevealRole: Equatable {
    /// 正在说的那句：新来就出字，说着时笔尖呼吸。
    case speaking
    /// 对话里最新的那段：看着时新到的才出字。
    case newest
    /// 别的：只接着自己已在出的。
    case landed
}

/// 一段一段的匀速：每次来字从此刻显示到的地方接着走，速度取基本速度与"积压在 `catchUp` 秒内追平"中较快的。
/// 每个字落下的时刻由它所在那一段算出，显影只看落下了多久：快慢不同时每个字长出来的样子一样。
/// 位置按 UTF-16 数，与系统给字形的位置同一个数法。
nonisolated struct RevealClock: Equatable {
    private struct Leg: Equatable {
        var at, from, to, rate: Double
        var ends: Double { at + max(0, to - from) / rate }
        var develop: Double { min(Motion.Reveal.develop, Motion.Reveal.front / rate) }
    }

    private var legs: [Leg]
    private(set) var length: Int

    init(shown length: Int, at t: Double) {
        self.length = length
        legs = [Leg(at: t, from: Double(length), to: Double(length), rate: Motion.Reveal.pace)]
    }

    var settles: Double { legs.last?.ends ?? 0 }
    var fedAt: Double { legs.last?.at ?? 0 }

    func head(_ t: Double) -> Double {
        guard let leg = legs.last else { return Double(length) }
        return min(leg.to, leg.from + leg.rate * max(0, t - leg.at))
    }

    /// 只留最近几段：更早那段里的字早显完了，查不到段就当显完。
    mutating func receive(_ count: Int, at t: Double) {
        let head = head(t)
        legs = legs.suffix(Self.kept) + [Leg(at: t, from: head, to: Double(count), rate: max(Motion.Reveal.pace, (Double(count) - head) / Motion.Reveal.catchUp))]
        length = count
    }

    /// 0 到 1；还没落下的是 nil。
    func progress(_ index: Int, at t: Double) -> Double? {
        let x = Double(index)
        guard x < head(t) else { return nil }
        guard let leg = legs.last(where: { $0.from <= x }) else { return 1 }
        return min(1, max(0, (t - leg.at - (x - leg.from) / leg.rate) / leg.develop))
    }

    private static let kept = 31
}

/// 一个对话区里出过字的那几段。一只时钟归一条消息（`revealEntry`），在它里面按文字认是哪一段。在跑的过程、正在说的那句还没落成哪一条，先不归谁，
/// 之后落下的那条（`newest`）来接：那句与它落库后的文字相同，或是后者的开头。早就在的消息文字再像也接不到：两条回答说了一样的话、
/// 上一条回答的开头正好是正在说的那几个字，它都不跟着重来。
/// 打开时就在的最新那段也记一笔（不出字），之后再排一遍不当新来的。别的段不记：往上翻时排出来的一串会把正在出的挤掉。
/// 只记着，不触发界面更新：每段的时钟由读它的 `MarkdownText` 在求值时取，求值几遍取的都是同一个。
@MainActor final class RevealLedger {
    private struct Entry {
        var text: String
        var clock: RevealClock?
        var owner: UUID?
        /// 起头时最新说的是哪条：它早说完了，接的不是它
        var after: UUID?

        func matches(_ text: String) -> Bool { self.text == text || clock != nil && text.hasPrefix(self.text) }
    }

    private var entries: [Entry] = []
    /// 对话里最新说的那条
    fileprivate(set) var newest: UUID?
    private var opened = Date.now.timeIntervalSinceReferenceDate
    /// 藏着（页不在前台、Cue 页露着另一面）时照样排着新来的，没人看，直接显示。
    fileprivate(set) var covered = false

    /// 离开（页不在前台、窗口看不见、应用在后台）后回来：接下来排出来的是离开期间到的，和刚打开时一样直接显示。
    func reopen() { opened = Date.now.timeIntervalSinceReferenceDate }

    func clock(for source: String, of owner: UUID?, length: @autoclosure () -> Int, role: RevealRole, at t: Double) -> RevealClock? {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let opening = covered || t - opened < Self.opening
        if let index = entries.lastIndex(where: { belongs($0, to: owner) && $0.matches(text) }) {
            guard var clock = entries[index].clock else { return nil }
            let length = length()
            if clock.length != length {
                if covered || opening && clock.fedAt < opened { clock = RevealClock(shown: length, at: t) } else { clock.receive(length, at: t) }
            }
            entries[index].text = text
            entries[index].clock = clock
            entries[index].owner = owner
            return role == .speaking || t < clock.settles + Self.linger ? clock : nil
        }
        guard role != .landed else { return nil }
        let length = length()
        let clock: RevealClock? = switch role {
        case .speaking: Self.start(shown: opening ? length : 0, of: length, at: t)
        case .newest where !opening: Self.start(shown: 0, of: length, at: t)
        case .newest, .landed: nil
        }
        // 最新那条一直记着：在跑的一轮中途说得多时把它挤掉的话，往上翻回去看它，会当成新来的从头出一遍
        if entries.count > Self.kept, let oldest = entries.firstIndex(where: { $0.owner == nil || $0.owner != newest }) { entries.remove(at: oldest) }
        entries.append(Entry(text: text, clock: clock, owner: owner, after: newest))
        return clock
    }

    private func belongs(_ entry: Entry, to owner: UUID?) -> Bool {
        entry.owner == owner || entry.owner == nil && owner == newest && owner != entry.after
    }

    private static func start(shown: Int, of length: Int, at t: Double) -> RevealClock {
        var clock = RevealClock(shown: shown, at: t)
        if shown < length { clock.receive(length, at: t) }
        return clock
    }

    /// 打开对话的这一会儿里排出来的都是早已在的，不出字。
    private static let opening = 1.0
    private static let linger = max(Motion.Reveal.develop, Motion.Reveal.penFade)
    private static let kept = 15
}

extension EnvironmentValues {
    @Entry var revealLedger: RevealLedger?
    /// 里面的字归哪条消息；在跑的过程、正在说的那句还没落成哪一条，是 nil
    @Entry var revealEntry: UUID?
}

extension View {
    func reveals(_ ledger: RevealLedger, newest: UUID? = nil) -> some View { modifier(Reveals(ledger: ledger, newest: newest)) }
}

private struct Reveals: ViewModifier {
    let ledger: RevealLedger
    let newest: UUID?
    @PageActive private var active
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        // 里面的字求值时就要用；第一次排就藏着的那份，`onChange` 来得晚了
        (ledger.newest, ledger.covered) = (newest, !active)
        return content
            .environment(\.revealLedger, ledger)
            .onChange(of: active && phase == .active) { _, watching in if watching { ledger.reopen() } }
    }
}

nonisolated struct RevealFrame {
    let clock: RevealClock
    let t: Double
    let pen: Double

    init(clock: RevealClock, t: Double, speaking: Bool, breathes: Bool) {
        self.clock = clock
        self.t = t
        pen = Self.pen(clock, at: t, speaking: speaking, breathes: breathes)
    }

    var head: Double { clock.head(t) }
    /// 显影做完的位置：它之前的字都已冷却成墨，画法与不出字时一样。
    var developed: Double { clock.head(t - Motion.Reveal.develop) }

    private static func pen(_ clock: RevealClock, at t: Double, speaking: Bool, breathes: Bool) -> Double {
        guard clock.head(t) >= Double(clock.length) else { return 1 }
        if speaking { return breathes ? 0.55 + 0.45 * cos((t - clock.settles) * 4.2) : 1 }
        return max(0, 1 - (t - clock.settles) / Motion.Reveal.penFade)
    }
}

/// 一块正文里出字中的那几段：每段排好的、有字的行，与那一段摆在这一块的哪里。
/// 行由画定住那几行的那一层（`SettledLines`）每画一遍记下，摆在哪由排版记下（`GroundedColumn`）；出字那一层（`RevealingColumn`）逐帧照着画还在长的那几行。
nonisolated final class RevealLines: @unchecked Sendable {
    nonisolated struct Line {
        let line: Text.Layout.Line
        let base: Int
        let low: Int
        let high: Int
        /// 它那一段的顶在这一块里多低
        var top: CGFloat = 0

        /// 这一行最后一个字之后的位置（整段话里）。
        var end: Int { base + high + 1 }
        /// 在这一块里的位置
        var rect: CGRect { line.typographicBounds.rect.offsetBy(dx: 0, dy: top) }
    }

    private let lock = NSLock()
    private var laid: [Int: [Line]] = [:]
    private var tops: [Int: CGFloat] = [:]
    private var stored: [Line] = []

    /// 从上往下。
    var all: [Line] { lock.withLock { stored } }

    /// 从整段话的第 `start` 个字起的那一段排成的行。
    func store(_ layout: Text.Layout, start: Int) -> [Line] {
        var paragraph = -1
        let lines = layout.numbered(after: &paragraph).map { Line(line: $0.line, base: start, low: $0.low, high: $0.high) }
        lock.withLock {
            laid[start] = lines
            join()
        }
        return lines
    }

    /// 出字中的各段（按起点）的顶；不在里面的不再出字。
    func place(_ tops: [Int: CGFloat]) {
        lock.withLock {
            guard tops != self.tops else { return }
            self.tops = tops
            laid = laid.filter { tops[$0.key] != nil }
            join()
        }
    }

    private func join() {
        stored = tops.sorted { $0.key < $1.key }.flatMap { start, top in
            (laid[start] ?? []).map { line in
                var line = line
                line.top = top
                return line
            }
        }
    }
}

nonisolated extension Text.Layout {
    /// 有字的行各在第几段（接着 `paragraph` 数）、那一段里的第几个字到第几个字。
    /// 系统给字形的位置每段从 0 数起（Xcode 27 实测），一行的开头不比上一行的结尾靠后、或上一行是空行，就是新的一段。
    func numbered(after paragraph: inout Int) -> [(line: Line, paragraph: Int, low: Int, high: Int)] {
        var lines: [(line: Line, paragraph: Int, low: Int, high: Int)] = [], previous: Int?
        for line in self {
            guard let first = line.first?.characterIndices.first, let last = line.last?.characterIndices.last else {
                paragraph += 1
                previous = nil
                continue
            }
            let low = first.offset, high = last.offset
            if previous.map({ low <= $0 }) ?? true { paragraph += 1 }
            previous = high
            lines.append((line, paragraph, low, high))
        }
        return lines
    }
}

nonisolated extension Text.Layout.CharacterIndex {
    /// 包着一个整数的冻结结构，没有公开取值的口子。
    var offset: Int { unsafeBitCast(self, to: Int.self) }
}

/// 出字的 `Text` 本身：只画整行都在 `inked` 之前的行（画法同不出字），顺手记下排好的行（`RevealLines`）。
/// `inked` 只在又有一行冷却下来时变，这一层一秒重画几次，不逐帧排版、重画整段。
nonisolated struct SettledLines: TextRenderer {
    let inked: Int
    let start: Int
    let lines: RevealLines

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        let rows = lines.store(layout, start: start), settled = rows.filter { $0.end <= inked }
        guard !settled.isEmpty else { return }
        RevealPainter.pin(rows.reduce(CGRect.null) { $0.union($1.rect) }, in: context)
        for row in settled { context.draw(row.line) }
    }
}

/// 还在长的那几行与笔尖：盖在各段 `Text` 上的几格画布逐帧画（`RevealingColumn`），用 `Text` 自己排好的行，与它画的同一处、同一套字形。
nonisolated struct RevealPainter {
    let frame: RevealFrame
    /// 这一块第一个字在整段话里的位置、最后一个字之后的位置。
    let start: Int
    let end: Int
    let cell: CGFloat
    let hot: Color
    let warm: Color

    /// 画到这一块的框外多远：光晕（外扩 8、模糊 4）与笔尖。画布只画自己框里的，铺得比这一块大这一圈。
    static let bleed: CGFloat = 12

    /// 画布一格多高
    static let tile: CGFloat = 240

    /// 从这一块的顶往下切成一格格，还有字在长的那几格的顶。一格的位置与大小从不变；回答再长，逐帧画的也只有眼下这几格。
    static func tiles(over lines: [RevealLines.Line], inked: Int) -> [CGFloat] {
        guard let last = lines.last else { return [] }
        let first = lines.first { $0.end > inked } ?? last
        return Array(stride(from: (first.rect.minY / tile).rounded(.down) * tile, to: last.rect.maxY + 2 * bleed, by: tile))
    }

    /// 对角各点一个看不见的点，这一层画过的地方就一直是整个 `box`。
    /// 系统把每层裁到只包住画过的地方，这块地方一变就换一块新的画面缓存：层当场挪过去、新画面却晚一帧才换上，旧画面整个错开几十点
    /// （macOS 27 录屏逐帧看：代码涌出来时中间空出一两行）；换一块还要主线程向渲染服务登记一次，几十行一起长时一秒停几百毫秒。
    static func pin(_ box: CGRect, in context: GraphicsContext) {
        var unseen = context
        unseen.opacity = 0.001
        let corners = [box.origin, CGPoint(x: box.maxX - 1, y: box.maxY - 1)]
        unseen.fill(Path { path in for corner in corners { path.addRect(CGRect(origin: corner, size: CGSize(width: 1, height: 1))) } }, with: .color(.black))
    }

    /// 笔尖在这一块里：出到了它、还没出过它的末尾，笔尖还没淡完。
    var penHere: Bool { frame.pen > 0 && Double(start) < frame.head && frame.head <= Double(end) + 1 }

    /// 在顶为 `top` 的这一格画布上画各段没画的那些行（有字在 `inked` 之后的）。
    func draw(_ lines: [RevealLines.Line], inked: Int, from top: CGFloat, on canvas: GraphicsContext, size: CGSize) {
        let t = frame.t, head = frame.head, developed = frame.developed
        let growing = lines.filter { $0.end > inked && Double($0.base + $0.low) < head }
        let here = growing.filter { $0.rect.minY < top + size.height && $0.rect.maxY + 2 * Self.bleed > top }
        guard penHere || !here.isEmpty else { return }
        Self.pin(CGRect(origin: .zero, size: size), in: canvas)
        var page = canvas
        page.translateBy(x: Self.bleed, y: Self.bleed - top)
        for item in here {
            var context = page
            context.translateBy(x: 0, y: item.top)
            if Double(item.base + item.high) < developed {
                context.draw(item.line)
                continue
            }
            for run in item.line {
                for slice in run {
                    guard let index = slice.characterIndices.first.map({ item.base + $0.offset }), let p = frame.clock.progress(index, at: t) else { continue }
                    if p >= 1 {
                        context.draw(slice)
                    } else {
                        var glyph = context
                        develop(slice, p, in: &glyph)
                    }
                }
            }
        }
        guard penHere, let last = growing.last ?? lines.last(where: { $0.end <= inked }) else { return }
        let tip = last.line.lazy.flatMap(\.self).last { slice in slice.characterIndices.first.map { Double(last.base + $0.offset) < head } ?? false }
        if let tip { pen(after: tip.typographicBounds.rect.offsetBy(dx: 0, dy: last.top), in: &page) }
    }

    /// 浮上来、网点聚成实心、从玫红经紫冷却回字自己的颜色，刚落下那一下带一点光。
    private func develop(_ slice: Text.Layout.RunSlice, _ p: Double, in context: inout GraphicsContext) {
        let rise = Self.smooth(p / 0.4), cover = Self.smooth(p / 0.45), heat = 1 - Self.smooth(p / 0.32), glow = 1 - Self.smooth(p / 0.22)
        let rect = slice.typographicBounds.rect.insetBy(dx: -2, dy: -2)
        context.translateBy(x: 0, y: (1 - rise) * 3)
        if glow > 0 {
            var halo = context
            halo.opacity = 0.32 * glow
            halo.addFilter(.blur(radius: 4))
            halo.drawLayer { layer in
                layer.draw(slice)
                layer.blendMode = .sourceAtop
                layer.fill(Path(rect.insetBy(dx: -8, dy: -8)), with: .color(hot))
            }
        }
        if rise < 1 { context.addFilter(.blur(radius: (1 - rise) * 1.5)) }
        context.drawLayer { layer in
            if cover < 1 { layer.clip(to: Self.dots(covering: rect, level: cover, cell: cell)) }
            layer.draw(slice)
            guard heat > 0 else { return }
            layer.blendMode = .sourceAtop
            layer.opacity = min(1, heat * 2)
            layer.fill(Path(rect), with: .color(heat > 0.5 ? warm.mix(with: hot, by: (heat - 0.5) * 2) : warm))
        }
    }

    private func pen(after glyph: CGRect, in context: inout GraphicsContext) {
        let height = glyph.height * 0.78, bar = CGRect(x: glyph.maxX + 1.5, y: glyph.midY - height / 2 + 0.5, width: 1.5, height: height)
        var caret = context
        caret.opacity = 0.55 * frame.pen
        caret.fill(Capsule().path(in: bar), with: .color(warm))
    }

    private static func smooth(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// 格子对齐排版的原点，跨字连成一片（`Halftone`）。
    private static func dots(covering rect: CGRect, level: Double, cell: CGFloat) -> Path {
        var path = Path()
        let x0 = Int((rect.minX / cell).rounded(.down)), x1 = Int((rect.maxX / cell).rounded(.up))
        let y0 = Int((rect.minY / cell).rounded(.down)), y1 = Int((rect.maxY / cell).rounded(.up))
        for y in y0..<y1 {
            for x in x0..<x1 where Halftone.bayer(x, y) < level {
                path.addRect(CGRect(x: CGFloat(x) * cell, y: CGFloat(y) * cell, width: cell, height: cell))
            }
        }
        return path
    }
}
