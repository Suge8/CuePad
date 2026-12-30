import CueStore
import Foundation
#if os(iOS)
import WidgetKit
#endif

/// 小组件的快照（共享容器里的文件；扩展不打开资料库）与跟着 Cue 此刻发布的东西（`AppServices.present`）只经这里写。
/// 只写内容真正变了的那份；小组件显示默认项目与 Cue，哪份变了只刷新显示它的那种小组件（刷新次数有系统预算）。
/// 每次运行的第一份全写、本地活动照发：留在共享容器与系统里的那份可能是旧版本写的，结构变了这版就解不出来（小组件读成空的），不能拿它比。
final class SnapshotPublisher {
    private let store: CueStore
    private let directory: URL
    private let present: @MainActor (_ digest: CueDigest, _ first: Bool, _ resend: Bool) async throws -> CueNow
    private var published: WidgetSnapshots?
    /// 手上最新的那份读出与它至少反映到的提交号：共用读取交来的、自己另读的，谁新留谁，落盘的总是它
    private var latest: (read: CueReading.Read, version: Int)?
    private var tickets = Tickets()
    private var turn: Task<Bool, any Error>?

    private struct Tickets {
        var any = 0
        var reading = 0
    }

    init(store: CueStore, directory: URL, present: @escaping @MainActor (_ digest: CueDigest, _ first: Bool, _ resend: Bool) async throws -> CueNow) {
        self.store = store
        self.directory = directory
        self.present = present
    }

    /// 观察的落点：共用读取交来的那份（`cueUpdates`）直接用，不另读库；共用读取出错停着时，这里也不会因为自己读不出而停。
    /// 钟面、本机情形变了而读出没变，也按手上最新那份重发一次。
    /// 号比手上那份小时内容未必更旧（号只是下限，见 `keep`），不拿它比，这一轮自己读一次库。
    /// 他刚来、刚走，共用读取里谁也不说离线（`Hearing`）：这里不跟着改口，自己照最近一次拉到的读。
    func write(_ read: CueReading.Read, version: Int) async throws {
        let behind = version < latest?.version ?? .min || store.awaitsMacs
        if !behind { keep(read, version) }
        try await enqueue(reading: behind, resend: false)
    }

    /// 等不到观察的几处直接调，自己读库：进入后台前（`resend`：岛按此刻重发一次，过时时刻从这时算）、推送叫醒拉完之后（回调一返回系统就可能挂起 App，`IOSAppDelegate`）。
    func writeSnapshots(resend: Bool = false) async throws {
        try await enqueue(reading: true, resend: resend)
    }

    /// 读库、发布活动与角标、落盘是一个单元，按到达先后串行（活动与角标会让出主线程）。读在轮到自己时才做，读出比手上那份新才换上。
    /// 后面还排着更新的请求时，前面的（不要重发的）直接跳过，由最后那个写手上最新的：
    /// 自己读库的只让后面同样读库的顶掉（交来的那份可能还没跟上库），交来的那份在排队时已收进 `latest`，谁排在后面都会写到它。
    /// 被跳过的也等到队尾那一份做完才返回：调用方（后台推送叫醒后的收尾、回到前台）返回时快照已按最新落盘，之后系统挂起 App 也不缺。
    private func enqueue(reading: Bool, resend: Bool) async throws {
        tickets.any += 1
        if reading { tickets.reading += 1 }
        let mine = tickets
        let previous = turn
        let turn = Task {
            _ = await previous?.result
            let superseded = reading ? mine.reading != self.tickets.reading : mine.any != self.tickets.any
            guard resend || !superseded else { return false }
            if reading {
                let version = store.commits
                keep(try await CueReading.Read.lastHeard(from: store), version)
            }
            let read = latest!.read
            try await render(read.widget!, read.digest, resend: resend)
            return true
        }
        self.turn = turn
        guard try await turn.value else { return await latestSnapshot(after: turn) }
    }

    /// 提交号是本进程内存里的计数（`CueStore.commits`），每个进程从 0 起：本进程写入落库后当场数，别的进程改库要等通知到了才数。
    /// 所以号只是"至少反映到这里"：共用读取取号后排队读，能读到号之后落库的；号相同的两份内容也可能不同。
    /// 相同时后到的留下，偶尔旧的会顶掉新的：那次改库的通知一数号，共用读取重读出不同的一份再交来，自己会好。
    private func keep(_ read: CueReading.Read, _ version: Int) {
        if version >= latest?.version ?? .min { latest = (read, version) }
    }

    private func latestSnapshot(after skipped: Task<Bool, any Error>) async {
        var awaited = skipped
        while let latest = turn, latest != awaited {
            awaited = latest
            _ = await latest.result
        }
    }

    private func render(_ content: WidgetContent, _ digest: CueDigest, resend: Bool) async throws {
        let now = try await present(digest, published == nil, resend)
        try publish(WidgetSnapshots(content, now: now))
    }

    private func publish(_ snapshots: WidgetSnapshots) throws {
        let old = published
        try write(snapshots.projects, over: old?.projects)
        let home = try write(snapshots.home, over: old?.home), cue = try write(snapshots.cue, over: old?.cue, same: { $0.same(as: $1) })
        #if os(iOS)
        if home { WidgetCenter.shared.reloadTimelines(ofKind: DefaultProjectSnapshot.widgetKind) }
        if cue { WidgetCenter.shared.reloadTimelines(ofKind: CueNow.widgetKind) }
        #endif
        published = snapshots
    }

    @discardableResult
    private func write<S: SnapshotFile & Equatable>(_ snapshot: S, over old: S?, same: (S, S) -> Bool = (==)) throws -> Bool {
        if let old, same(snapshot, old) { return false }
        try Snapshots.write(snapshot, to: directory)
        return true
    }
}
