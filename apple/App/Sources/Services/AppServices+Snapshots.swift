import CueStore
import Foundation
#if os(iOS)
import UIKit
#endif

extension AppServices {
    func startSnapshots() {
        follow(stopping: { String(localized: "小组件与灵动岛已停止更新") }) {
            for await seen in self.cueUpdates() {
                guard seen.read.widget != nil else { continue }
                try await self.snapshots.write(seen.read, version: seen.version)
            }
        }
    }

    #if os(iOS)
    /// 实时活动只能在前台开：启动到变成 active 之前（inactive）也算前台，库读完的第一份就能开，不等下一次变化。
    private static var inForeground: Bool { UIApplication.shared.applicationState != .background }
    #endif

    /// 岛上那一份此刻算数。Mac 更新岛走中转，收得到近况就行；手机开岛要先把推送地址传给 Mac，传不出去时开了也没有谁更新它
    var knowsActivityState: Bool {
        #if os(iOS)
        syncing.state.reconciled && syncing.reachesHost
        #else
        syncing.state.reconciled && speech.hearsOthers
        #endif
    }

    func activityState(_ digest: @autoclosure () throws -> CueDigest) throws -> CueActivityState? {
        guard knowsActivityState else { return nil }
        return try ActivityPush.fitted(CueActivityState(now: Self.cueNow(try digest(), at: speech, local: CueNow.Local(waiting: nil, here: nil))))
    }

    func activityNewest(_ digest: CueDigest) -> CueNow.Item? {
        var moment = speech
        moment.now = .now
        return CueNow.newest(digest, at: moment)
    }

    static func cueNow(_ digest: CueDigest, at moment: Speech.Moment, local: CueNow.Local, rows: Int = CueNow.itemLimit) -> CueNow {
        var moment = moment
        moment.now = .now
        return DebugHooks.cueNow ?? CueNow(digest, at: moment, local: local, rows: rows)
    }

    var cueLocal: CueNow.Local {
        #if os(macOS)
        let here: String? = hostID
        #else
        let here: String? = nil
        #endif
        return CueNow.Local(waiting: CueGate.of(self, running: nil, name: nil).waitingReason, here: here)
    }

    func resendSnapshots() async {
        do {
            try await snapshots.writeSnapshots(resend: true)
        } catch {
            reportIssue(StartupIssue(String(localized: "小组件更新失败"), error))
        }
    }

    func present(_ digest: CueDigest, first: Bool, resend: Bool) async throws -> CueNow {
        let now = Self.cueNow(digest, at: speech, local: cueLocal)
        #if os(iOS)
        await cueActivity?.show(try ActivityPush.fitted(CueActivityState(now: now)), resend: resend || first, foreground: Self.inForeground)
        await alerts?.showBadge(now.needsYou)
        #endif
        return now
    }
}

nonisolated struct WidgetSnapshots: Equatable, Sendable {
    var projects: ProjectsSnapshot
    var home: DefaultProjectSnapshot
    var cue: CueNow

    init(_ content: WidgetContent, now: CueNow) {
        projects = content.projects
        home = content.home
        cue = now
    }

    static func == (a: Self, b: Self) -> Bool { a.projects == b.projects && a.home == b.home && a.cue.same(as: b.cue) }
}

nonisolated struct WidgetContent: Equatable, Sendable {
    var projects: ProjectsSnapshot
    var home: DefaultProjectSnapshot
}

extension CueStore {
    fileprivate static let widgetCardLimit = 5

    func widgetContent() throws -> WidgetContent {
        let cards = try cards(in: Project.defaultID).filter { !$0.isFolder }
        let latest = cards.sorted { $0.edited > $1.edited }.prefix(Self.widgetCardLimit)
        let home = try project(Project.defaultID)
        return WidgetContent(
            projects: ProjectsSnapshot(projects: try projects().map {
                ProjectsSnapshot.Entry(id: $0.id, name: $0.name, color: $0.color, icon: $0.icon)
            }),
            home: DefaultProjectSnapshot(
                name: home?.name ?? "",
                cards: try latest.map {
                    DefaultProjectSnapshot.Card(id: $0.id, title: $0.isTask ? try name(of: $0).title : $0.heading, modifiedAt: $0.edited)
                },
                total: cards.count,
                cover: home.map { ProjectCover(ProjectIcon(stored: $0.icon)).rawValue }))
    }
}
