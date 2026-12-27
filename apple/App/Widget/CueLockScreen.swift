#if os(iOS)
import CueStore
import SwiftUI
import WidgetKit

/// 锁屏卡与桌面小组件说的是同一件：等你的 > 新回复 > 在忙几件 > 刚做完的 > 一句现状。
struct Poster {
    enum Head {
        /// 等你的那一问与它的那一件等了多久起算的时刻：锁屏在问题底下写的“已等”是这一问的，不是最早那件等你的。
        case wait(CueNow.Wait, since: Date?)
        case item(CueNow.Item)
        case count(Int)
        case line(String)
    }

    let tone: CueNow.Tone
    let head: Head
    let step: String?
    let rows: [CueNow.Item]

    init(_ now: CueNow, stale: Bool) {
        var items = now.items.filter { $0.kind != .resting }
        func take(_ kind: CueNow.Item.Kind) -> CueNow.Item? {
            guard let index = items.firstIndex(where: { $0.kind == kind }) else { return nil }
            return items.remove(at: index)
        }
        var step: String?
        var tone = now.keyTone
        if let first = now.first {
            head = .wait(first, since: take(.asks)?.since)
        } else if let reply = take(.reply) {
            head = .item(reply)
        } else if now.tally.moving > 0 {
            head = .count(now.tally.moving)
            step = switch now.cue {
            case .working(let woke, let doing, _): doing ?? woke ?? CueNow.thinking
            case .hearing: String(localized: "你的话在路上")
            case .away(let reason, _): reason
            case .idle: nil
            }
        } else if !now.isBusy, let done = take(.done) {
            head = .item(done)
            tone = .done
        } else {
            head = .line(Self.quietLine(now))
        }
        self.tone = stale ? .quiet : tone
        self.step = step
        rows = Array(items.prefix(4))
    }

    private static func quietLine(_ now: CueNow) -> String {
        switch now.cue {
        case .away(let reason, _): reason
        case .hearing: String(localized: "你的话在路上")
        case .working(let woke, let doing, _): doing ?? woke ?? CueNow.thinking
        case .idle:
            if now.unconfirmed {
                String(localized: "状态未确认")
            } else if let counts = Dotted(now.counts.map(\.words)).nonEmpty {
                counts.visible
            } else {
                now.elsewhere ?? String(localized: "手上没有事")
            }
        }
    }

    /// 这件写成一句（桌面小组件里 Cue 说的那句）与它说的是哪一处：等你回答的，那一句是问你的话、底下一小行是哪个会话
    var said: (line: String, about: String?) {
        switch head {
        case .wait(let wait, _): wait.detail.map { ($0, wait.title) } ?? (wait.title, nil)
        case .item(let item): (item.name, nil)
        case .count(let count): (String(localized: "\(count) 工作中"), step)
        case .line(let line): (line, nil)
        }
    }

    var eyebrow: (status: SessionShown.Status?, label: String)? {
        switch head {
        case .wait: (.asking, CueNow.Item.Kind.asks.label)
        case .item(let item): item.label.map { (item.status, $0) }
        case .count, .line: nil
        }
    }
}

struct CueLockScreen: View {
    let now: CueNow
    let stale: Bool
    @Environment(\.palette) private var palette
    @Environment(\.isActivityFullscreen) private var fullscreen
    @Environment(\.self) private var environment

    /// 系统给锁屏这一块封顶 160pt。
    private static let height: CGFloat = 158
    private static let figure: CGFloat = 108
    private static let beside: CGFloat = 109

    var body: some View {
        let poster = Poster(now, stale: stale)
        let signal = palette.signal(poster.tone)
        ViewThatFits(in: .vertical) {
            ForEach((0...poster.rows.count).reversed(), id: \.self) { content(poster, signal, rows: $0) }
        }
        .padding(.top, 13).padding(.bottom, 6).padding(.horizontal, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .frame(height: Self.height)
        .background(alignment: .bottomTrailing) {
            // 卡的底是状态色、与系统深浅无关：头像身子外面的小记号按这张卡的深浅取色（`CueLine.Paint.mark`）
            CueLineFace(now.beat).frame(width: Self.figure, height: Self.figure)
                .environment(\.colorScheme, Self.dark(signal.fill.resolve(in: environment)) ? .dark : .light)
                .rotationEffect(.degrees(-5)).offset(x: -8, y: 24)
        }
        .opacity(stale ? CueActivityViews.staleOpacity : 1)
        // 底自己画：`activityBackgroundTint` 是给玻璃染色，染成什么跟着壁纸走，深壁纸上压暗发红、字的对比掉到 3 上下，系统接在卡底下的首次询问也染成一片。
        // 待机时要铺满整屏，只有它做得到，那时归它
        .background(fullscreen ? .clear : signal.fill)
        .activityBackgroundTint(fullscreen ? signal.fill : nil)
    }

    private static func dark(_ c: Color.Resolved) -> Bool { 0.2126 * Double(c.red) + 0.7152 * Double(c.green) + 0.0722 * Double(c.blue) < 0.5 }

    private func content(_ poster: Poster, _ signal: Palette.Signal, rows: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let eyebrow = poster.eyebrow {
                HStack(spacing: 5) {
                    KindMark(status: eyebrow.status, side: IslandType.rowMark)
                    Text(eyebrow.label)
                }
                .font(IslandType.posterWord).foregroundStyle(signal.soft).padding(.bottom, 2)
            }
            title(poster, signal)
            VStack(alignment: .leading, spacing: 0) {
                under(poster, signal)
                if let step = poster.step {
                    Text(step).font(IslandType.posterWord).foregroundStyle(signal.soft).lineLimit(1).padding(.top, 2)
                }
                VStack(spacing: 0) {
                    ForEach(poster.rows.prefix(rows)) { PosterRow(item: $0, signal: signal).transition(.blurReplace) }
                }
                .padding(.top, 5)
                if stale { Text(now.at, style: .relative).font(IslandType.posterWord).foregroundStyle(signal.soft).padding(.top, 4) }
            }
            .padding(.trailing, Self.beside)
        }
    }

    @ViewBuilder private func title(_ poster: Poster, _ signal: Palette.Signal) -> some View {
        switch poster.head {
        case .wait(let wait, _):
            Link(destination: wait.open) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(wait.title).font(wait.detail == nil ? IslandType.posterQuestion : IslandType.posterTitle).foregroundStyle(signal.ink)
                        .lineLimit(wait.detail == nil ? 2 : 1).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                    if let detail = wait.detail { Text(detail).font(IslandType.posterWord).foregroundStyle(signal.soft).lineLimit(1) }
                }
            }
        case .item(let item):
            Text(item.name).font(IslandType.posterTitle).foregroundStyle(signal.ink).lineLimit(1)
        case .count(let count):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(count, format: .number).font(IslandType.posterBig).monospacedDigit().foregroundStyle(signal.ink)
                    .contentTransition(.numericText())
                Text("工作中").font(IslandType.posterHeadWord).foregroundStyle(signal.soft)
            }
            .frame(height: 44)
            .accessibilityElement(children: .ignore).accessibilityLabel(Text("\(count) 工作中"))
        case .line(let line):
            Text(line).font(IslandType.posterTitle).foregroundStyle(signal.ink).lineLimit(1)
        }
    }

    @ViewBuilder private func under(_ poster: Poster, _ signal: Palette.Signal) -> some View {
        switch poster.head {
        case .wait(_, let since):
            if let since = since ?? now.clock { big(since, waiting: true, signal) }
        case .item(let item):
            if item.kind != .done { big(item.since, waiting: item.kind == .asks || item.kind == .reply, signal) }
        case .count:
            EmptyView()
        case .line:
            if !stale, let since = now.clock { big(since, waiting: now.needsYou > 0, signal) }
        }
    }

    private func big(_ since: Date, waiting: Bool, _ signal: Palette.Signal) -> some View {
        ElapsedReading(since: since, waiting: waiting, word: IslandType.posterHeadWord, number: IslandType.posterBig, tint: signal.ink)
            .foregroundStyle(signal.soft).minimumScaleFactor(0.6).frame(height: 44)
    }
}

private struct PosterRow: View {
    let item: CueNow.Item
    let signal: Palette.Signal

    var body: some View {
        HStack(spacing: 6) {
            KindMark(status: item.status, side: IslandType.rowMark).foregroundStyle(signal.soft)
            Text(item.name).font(IslandType.posterRow).lineLimit(1)
            Spacer(minLength: 4)
            if item.tone == .moving {
                ActivityElapsed(since: item.since).font(IslandType.posterTime).minimumScaleFactor(0.7).frame(width: IslandType.posterTimeWidth, alignment: .trailing)
            } else {
                if let label = item.label { Text(label).font(IslandType.posterRow).fixedSize() }
            }
        }
        .foregroundStyle(signal.ink)
        .frame(height: 21)
        .accessibilityElement(children: .ignore).accessibilityLabel(Dotted(item.name, item.label).spoken)
    }
}
#endif
