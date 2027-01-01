import SwiftUI

/// 段界只看条目自己，不看它排第几：所以对话怎么变都只动挨着变化的那一段（新的一条长在最新那段、上面再排开只是最上面那段变长或多出几段、最早的掉出读的范围、中间回来一条，别的段条目不变）。
/// 按位置切的话最早那条一掉每段都往前挪一条，离屏空白按旧的高排，几十段的差加起来能有几屏，贴着最新时可见区落在内容外、整屏空白。
/// 段由 `segment` 排，交出来的要只按内容比较（`equatable()`）：没变的段不重算也不重排，系统直接用上次量好的尺寸。
///
/// 最新那头与要跳去的地方一直是真的，回到最新、跳过去落下的那一帧不露空白，不用等"到了屏上"的回报。
/// 正在读的那一条也是：别处来了、挪了一条，它可能划进另一段，那一段先换成空白的话就认不出它在哪了，画面跟着它原来那一段走。
/// 哪几段在屏上、量过的段多高都出自排版的记录（`ChatAnchor`，列与段排的时候记下，滚动区每次读数按可见区算出在屏上的段），不给每段挂几何读数，
/// 也不按系统的滚进滚出通知（`onScrollVisibilityChange`）：那个通知管的是在不在屏幕上，页一被盖住（回到列表、推入别的页）就报全都不在，
/// 回来时没再报或报晚了，除最新一段全是空白。
/// 其余换成量好的那么高的空白：挂着的视图数不随翻过的深度变多（整列都挂着时，翻到 300 轮前排开一段要 200ms 以上）。
/// 没量过的段按各条量过的高估成空白（段界随窗口挪，段对不上时条还认得；没量过的条按量过的平均），到它挨着屏上那几段时才真排、记下实测，
/// 差由滚动区按正在读的那一条补（`ChatAnchor`）：一下跳到很早的一条时窗口从那条排到最新，中间几百轮全真排一遍主线程要卡两三秒。
/// 一条都没量过（刚打开）时没得估，照真的排。
/// 和懒加载栈整列靠估不同：最新那段、要跳去的那段和它们挨着的一直是真的，贴底与按条跳都落在真内容上，估错的只是离屏那几段的高。
/// 空白沿用最后一次实测的高，不按宽反比缩放：表格、代码、短行与留白不随宽反比变化，那样会把整列系统性地估高或估矮。
/// 改宽只重排挂着的段；空白换成真的时更新实测，正在读的不动由滚动区按那一条补（`ChatAnchor`），不为求离屏的准确高度重排全部历史。
/// 段的视图体用 `ChatRows` 排各条：它记下各条在段里的位置，滚动区才认得出正在读的是哪一条；段量过的高也是它记下时才认。
struct ChatSegments<Item: Identifiable, Segment: View>: View where Item.ID == UUID {
    let items: [Item]
    let window: ChatWindow
    let size: Int
    var spare = 1
    /// 离上一条多远，照各条之间的不说（`ChatGap`）：一段的头一条，说的是这一段离上一段多远
    var gap: (Item) -> CGFloat? = { _ in nil }
    /// 要带着进场来的那几种怎么进来：等上面让开再淡入的（`AnyTransition.arrival`），在跑时说的话。新到的正好起了一段时这一段是整段插进来的，段里各条自己的进场不播，
    /// 它实着从终位下方滑上来、压着留在原处的角色过：末尾新到的段（排在排过的段后面、里面没有排过的）有这种，整段照它的进场来。
    /// 往上翻排开的段在排过的段前面，不算；晚到的一条插在中间、正好新起一段，后面已经摆着的几条划了进来，也不算——整段照它来的话那几条先没了再淡回来。
    var arrives: (Item) -> AnyTransition? = { _ in nil }
    @ViewBuilder let segment: (ArraySlice<Item>) -> Segment
    @Environment(\.chatTarget) private var target
    @Environment(\.chatAnchor) private var anchor
    @Environment(\.chatLift) private var lift

    private struct Run: Identifiable {
        let id: Item.ID
        let range: Range<Int>
        let index: Int
    }

    var body: some View {
        let from = max(0, items.count - window.count), onScreen = lift?.reading.onScreen ?? []
        let runs = Self.runs(items, size: size, from: from)
        let wanted = [target, anchor?.row].compactMap { id in items.firstIndex { $0.id == id } }
        let shown = runs.filter { run in
            run.index == runs.count - 1 || onScreen.contains(run.id) || wanted.contains(where: run.range.contains)
        }.map(\.index)
        if from > 0 { EarlierRow(count: window.earlier, action: window.showEarlier).transition(.entry) }
        let laid = anchor?.laidRuns ?? [], firstLaid = runs.firstIndex { laid.contains($0.id) } ?? runs.count
        let blanks = anchor?.blanks(runs.map { ($0.id, items[$0.range].map(\.id)) }) ?? []
        ForEach(runs) { run in
            let new = run.index > firstLaid && !laid.contains(run.id) && items[run.range].allSatisfy { anchor?.laid($0.id) == false }
            let real = shown.contains { abs($0 - run.index) <= spare }
            cell(run, blank: real || blanks.isEmpty ? nil : blanks[run.index])
                .layoutValue(key: ChatGap.self, value: run.index > 0 ? gap(items[run.range.lowerBound]) : nil)
                .transition(.asymmetric(insertion: new ? items[run.range].lazy.compactMap(arrives).first ?? .identity : .identity, removal: .identity))
        }
    }

    /// 窗口从一段中间排起时，那一段照样按它真正的头认、按它切：再往上排开只是它变长。按窗口里的头一条认的话，每排开一次它就换成新的一段，
    /// 段里各条重建重排、展开着的收起，旧的那份还要等下一次更新才撤走：连着点 ↑ 时两份叠着画。
    private static func runs(_ items: [Item], size: Int, from: Int) -> [Run] {
        func begins(_ item: Item) -> Bool { UInt(bitPattern: item.id.hashValue) % UInt(size) == 0 }
        var runs: [Run] = [], start = items[..<min(from + 1, items.count)].lastIndex(where: begins) ?? 0
        for index in start..<items.count where index > start && (index - start >= 2 * size || begins(items[index])) {
            if index > from { runs.append(Run(id: items[start].id, range: max(start, from)..<index, index: runs.count)) }
            start = index
        }
        if start < items.count { runs.append(Run(id: items[start].id, range: max(start, from)..<items.count, index: runs.count)) }
        return runs
    }

    @ViewBuilder private func cell(_ run: Run, blank height: CGFloat?) -> some View {
        if let height {
            Color.clear.frame(height: height).layoutValue(key: ChatRun.self, value: ChatRun(id: run.id, real: false))
        } else {
            segment(items[run.range]).environment(\.chatRun, run.id).layoutValue(key: ChatRun.self, value: ChatRun(id: run.id, real: true))
        }
    }
}

struct EarlierRow: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        let title: LocalizedStringResource = "更早的 \(count) 条"
        // 合并：图标是按名字取的图，单独成元素时读屏念出素材名
        ChatMarker(action: action) { Label(title, icon: .earlier).labelStyle(.titleAndIcon).accessibilityElement(children: .ignore).accessibilityLabel(Text(title)) }
    }
}
