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

/// 一段一段的匀速：每次来字从此刻显示到的地方接着走，速度取基本速度与"来的字 `catchUp` 秒内出完"中较快的。
/// 每个字落下的时刻由它所在那一段算出，显影只看落下了多久：快慢不同时每个字长出来的样子一样。
/// 位置按 UTF-16 数，与系统给字形的位置同一个数法。
nonisolated struct RevealClock: Equatable {
    private struct Leg: Equatable {
        var at, from, to, rate: Double
        var ends: Double { at + max(0, to - from) / rate }
        var develop: Double { min(Motion.Reveal.develop, Motion.Reveal.front / rate) }
        func time(of index: Int) -> Double { at + (Double(index) - from) / rate }
    }

    private var legs: [Leg]
    private(set) var length: Int
    /// 最后一次来字
    private(set) var fedAt: Double

    init(shown length: Int, at t: Double) {
        (self.length, fedAt) = (length, t)
        legs = [Leg(at: t, from: Double(length), to: Double(length), rate: Motion.Reveal.pace)]
    }

    var settles: Double { legs.last?.ends ?? 0 }

    /// `t` 时正走着的那一段
    private func leg(_ t: Double) -> Leg { legs.last { $0.at <= t } ?? legs[0] }

    func head(_ t: Double) -> Double {
        let leg = leg(t)
        return min(leg.to, leg.from + leg.rate * max(0, t - leg.at))
    }

    /// 落到了此刻能落的最后一个字，歇着从什么时候起；还在落的没有
    func rests(at t: Double) -> Double? {
        let ends = leg(t).ends
        return ends <= t ? ends : nil
    }

    /// `t` 时来的，`wait` 之后才接着往下落：这之前会落到哪、露多高都早已定了，来多少、来得多密都不让它们跳。
    /// 里面的字都显完了的那几段不留，查不到段就当显完。
    mutating func receive(_ count: Int, at t: Double, after wait: Double = Motion.Reveal.lead) {
        legs.removeFirst(legs.dropFirst().prefix { $0.at + Motion.Reveal.develop < t }.count)
        let at = t + wait, head = head(at)
        legs.append(Leg(at: at, from: head, to: Double(count), rate: max(Motion.Reveal.pace, (Double(count) - head) / (Motion.Reveal.catchUp - wait))))
        (length, fedAt) = (count, t)
    }

    /// 以第 `index` 个字开头的那一行最早什么时候开始让出来
    func opens(_ index: Int) -> Double { time(of: index) - Motion.Reveal.lead }

    /// 它让出了几成：落下时正好让完。`row`：一整行多少个字
    func opened(_ index: Int, row: Int, at t: Double) -> Double {
        guard let leg = leg(of: index) else { return 1 }
        return Motion.smooth(1 - (leg.time(of: index) - t) / min(Motion.Reveal.lead, Motion.Reveal.rows * Double(row) / leg.rate))
    }

    /// 0 到 1；还没落下的是 nil。
    func progress(_ index: Int, at t: Double) -> Double? {
        let x = Double(index)
        guard x < head(t) else { return nil }
        guard let leg = legs.last(where: { $0.from <= x }) else { return 1 }
        return min(1, max(0, (t - leg.at - (x - leg.from) / leg.rate) / leg.develop))
    }

    /// 显影做完的位置：它之前的字都已冷却成墨，画法与不出字时一样。
    func developed(_ t: Double) -> Double {
        for (index, leg) in legs.enumerated() {
            let end = index + 1 < legs.count ? legs[index + 1].from : leg.to
            guard leg.from < end else { continue }
            let at = leg.from + leg.rate * (t - leg.at - leg.develop)
            if at < end { return max(leg.from, at) }
        }
        return Double(length)
    }

    /// 第 `index` 个字落下的时刻；早就落下的、打开时就在的是最早
    func time(of index: Int) -> Double { leg(of: index)?.time(of: index) ?? -.infinity }

    /// 它在哪一段里落下；早就落下的、打开时就在的没有
    private func leg(of index: Int) -> Leg? { legs.last { $0.from <= Double(index) && Double(index) < $0.to } }

    /// 最后一个字落下后，显影与笔尖淡完要这么久
    static let linger = max(Motion.Reveal.develop, Motion.Reveal.penFade)
}

/// 一段话出到哪：它的时钟，与排好的行。正在说的那句落进对话换一个视图来画时，照这份行接着画，不用等新的那份排完。
nonisolated struct Reveal {
    let clock: RevealClock
    let lines: RevealLines

    /// 整条都已经出来了的样子
    var whole: Reveal { Reveal(clock: RevealClock(shown: clock.length, at: 0), lines: lines) }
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
        let lines = RevealLines()
        var owner: UUID?
        /// 起头时最新说的是哪条：它早说完了，接的不是它
        var after: UUID?

        func matches(_ text: String) -> Bool { self.text == text || clock != nil && text.hasPrefix(self.text) }
    }

    private var entries: [Entry] = []
    /// 对话里最新说的那条
    fileprivate(set) var newest: UUID?
    private var opened = Date.now.timeIntervalSinceReferenceDate
    /// 藏着：页不在前台、Cue 页露着另一面
    fileprivate var hidden = false
    fileprivate weak var anchor: ChatAnchor?
    /// 藏着，或对话末尾不在眼前（往上翻着、停在长回答的第一句）时照样排着新来的，没人看，直接显示：逐字显出一秒要重排十来遍。
    private var covered: Bool { hidden || anchor?.showsEnd == false }

    /// 离开（页不在前台、窗口看不见、应用在后台）后回来：接下来排出来的是离开期间到的，和刚打开时一样直接显示。
    func reopen() { opened = Date.now.timeIntervalSinceReferenceDate }

    /// 没出过字的是 `nil`；出完了的照样给
    func reveal(for source: String, of owner: UUID?, length: @autoclosure () -> Int, role: RevealRole, at t: Double) -> Reveal? {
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
            return Reveal(clock: clock, lines: entries[index].lines)
        }
        guard role != .landed else { return nil }
        let length = length()
        let clock: RevealClock? = switch role {
        case .speaking: Self.start(shown: opening ? length : 0, of: length, at: t)
        // 整条一起到的当场就落：后面有哪几行都已知道，头几行要的地方随它一起来
        case .newest where !opening: Self.start(shown: 0, of: length, at: t, after: 0)
        case .newest, .landed: nil
        }
        // 最新那条一直记着：在跑的一轮中途说得多时把它挤掉的话，往上翻回去看它，会当成新来的从头出一遍
        if entries.count > Self.kept, let oldest = entries.firstIndex(where: { $0.owner == nil || $0.owner != newest }) { entries.remove(at: oldest) }
        let entry = Entry(text: text, clock: clock, owner: owner, after: newest)
        entries.append(entry)
        return clock.map { Reveal(clock: $0, lines: entry.lines) }
    }

    private func belongs(_ entry: Entry, to owner: UUID?) -> Bool {
        entry.owner == owner || entry.owner == nil && owner == newest && owner != entry.after
    }

    private static func start(shown: Int, of length: Int, at t: Double, after wait: Double = Motion.Reveal.lead) -> RevealClock {
        var clock = RevealClock(shown: shown, at: t)
        if shown < length { clock.receive(length, at: t, after: wait) }
        return clock
    }

    /// 打开对话的这一会儿里排出来的都是早已在的，不出字。
    private static let opening = 1.0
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
    @Environment(\.windowPhase) private var window
    @Environment(\.chatAnchor) private var anchor

    func body(content: Content) -> some View {
        // 里面的字求值时就要用；第一次排就藏着的那份，`onChange` 来得晚了
        (ledger.newest, ledger.hidden, ledger.anchor) = (newest, !active, anchor)
        return content
            .environment(\.revealLedger, ledger)
            .onChange(of: active && window.now == .active) { _, watching in if watching { ledger.reopen() } }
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
    var developed: Double { clock.developed(t) }

    private static func pen(_ clock: RevealClock, at t: Double, speaking: Bool, breathes: Bool) -> Double {
        guard let rest = clock.rests(at: t) else { return 1 }
        if speaking { return breathes ? 0.55 + 0.45 * cos((t - rest) * 4.2) : 1 }
        return max(0, 1 - (t - rest) / Motion.Reveal.penFade)
    }
}

/// 排好的一行：在整段话里从第几个字到第几个字，在这一块里的哪。
/// 排好就不再变；系统的 `Text.Layout.Line` 没标 `Sendable`，排版（可能不在主线程）要拿着它。
nonisolated struct RevealLine: @unchecked Sendable {
    let line: Text.Layout.Line
    /// 它那一段从整段话的第几个字起；头一个、最后一个字在那一段里数第几
    let base: Int
    let low: Int
    let high: Int
    /// 它那一份 `Text` 的顶在这一块里多低
    var top: CGFloat = 0

    /// 这一行头一个字的位置（整段话里）
    var start: Int { base + low }
    /// 这一行最后一个字之后的位置（整段话里）。
    var end: Int { base + high + 1 }
    /// 在这一块里的位置
    var rect: CGRect { line.typographicBounds.rect.offsetBy(dx: 0, dy: top) }
}

/// 一段话排好的、有字的行。每份 `Text` 画的时候记下自己的几行，摆在哪由排版记下（`GroundedColumn`）；出字那一层逐帧照着画还在长的那几行。
/// 只记着，不触发界面更新：要它的那一层逐帧在读。
nonisolated final class RevealLines: @unchecked Sendable {
    /// 不再出字：他跳去看某一处时当场整条摆出来了。换一个视图接着画也认
    @MainActor var finished = false

    private struct Row {
        var lines: [RevealLine] = []
        /// 记到整段话的第几个字；还没画过的是 `nil`
        var end: Int?
        var top: CGFloat = 0
    }

    private let lock = NSLock()
    /// 各份 `Text`，按它的头一个字
    private var rows: [Int: Row] = [:] {
        didSet { joined = nil }
    }
    private var joined: [RevealLine]?

    /// 一份 `Text` 排成的行：里面各段从整段话的第几个字起，这一份到哪为止。这一截字以前是分成几份、还是断在别处记的，都由它接替。
    func store(_ layout: Text.Layout, starts: [Int], end: Int) {
        var paragraph = -1
        let lines = layout.numbered(after: &paragraph).filter { starts.indices.contains($0.paragraph) }
            .map { RevealLine(line: $0.line, base: starts[$0.paragraph], low: $0.low, high: $0.high) }
        lock.withLock {
            rows = rows.filter { $0.key <= starts[0] || $0.key >= end }
            rows[starts[0], default: Row()].lines = lines
            rows[starts[0]]?.end = end
        }
    }

    /// 几份 `Text`（按头一个字）的顶
    func place(_ tops: [Int: CGFloat]) {
        lock.withLock {
            guard tops.contains(where: { rows[$0]?.top != $1 }) else { return }
            for (start, top) in tops { rows[start, default: Row()].top = top }
        }
    }

    /// 在 `span` 里的那几行，从上往下；`whole`：这一块的字都在里面了，没有刚到、还没排完的
    func laid(in span: Range<Int>) -> (lines: [RevealLine], whole: Bool) {
        lock.withLock {
            (all().filter { span.contains($0.base) }, rows.contains { span.contains($0.key) && $0.value.end == span.upperBound })
        }
    }

    /// 从上往下。各份一份份记进来，要读时才接成一串
    private func all() -> [RevealLine] {
        if let joined { return joined }
        let all = rows.sorted { $0.key < $1.key }.flatMap { _, row in
            row.lines.map { line in
                var line = line
                line.top = row.top
                return line
            }
        }
        joined = all
        return all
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
