#if os(iOS)
import CueStore
import Foundation
import Synchronization
import Testing
@testable import CuePad

/// 审查 #625 末四个提交（d07cb3a04 多做的那一层）：小组件写快照时"只留更新的那份"按提交号比。
/// 共用读取交来的号是"读之前数到的"，只是下限：它真正读到的可能比号新。
@Suite(.releasesLibraries)
struct ReviewWidgetVersionTests {
    let app = TestApp()
    var services: AppServices { app.services }
    var snapshots: URL { services.location.snapshotsDirectory }

    /// 先后次序用固定的挡板造：另起一个观察，它的第一次读在重读那条队列上停住，共用读取取了号就只能排在它后面。
    /// 1. 建「甲」：共用读取醒来取号 V，排队等读。
    /// 2. 建「乙」（号到 V+1），推送叫醒那一路自己读库（号 V+1，读到甲乙）并落盘。
    /// 3. 建「丙」（号到 V+2），放开挡板：共用读取这才读，读到甲乙丙，却带着号 V 交来，比手上的 V+1 旧，被丢掉；
    ///    它接着按 V+2 再读，读出与上一份一样，不再交。快照停在「乙」。
    @Test func 审_推送叫醒自己读了一份之后_共用读取带着较小的号交来更新的内容_小组件应当写到最新() async throws {
        services.startSnapshots()
        _ = try await services.store.createCard(body: "起点")
        try await eventually("快照里有起点") { Snapshots.read(DefaultProjectSnapshot.self, from: snapshots)?.cards.first?.title == "起点" }
        try await Task.sleep(for: .milliseconds(300))

        let gate = Gate()
        let blocker = Task {
            for try await _ in services.store.observe({ _ -> Int in gate.hold(); return 0 }) {}
        }
        defer { gate.open(); blocker.cancel() }
        try await eventually("挡板停在重读队列上") { gate.entered }

        _ = try await services.store.createCard(body: "甲")
        try await Task.sleep(for: .milliseconds(300))
        _ = try await services.store.createCard(body: "乙")
        try await services.snapshots.writeSnapshots()
        let afterWake = Snapshots.read(DefaultProjectSnapshot.self, from: snapshots)?.cards.first?.title
        _ = try await services.store.createCard(body: "丙")
        gate.open()

        try await Task.sleep(for: .seconds(1.5))
        let shown = Snapshots.read(DefaultProjectSnapshot.self, from: snapshots)?.cards.map(\.title)
        #expect(shown?.first == "丙", "推送叫醒后落盘的是 \(afterWake ?? "无")；放开挡板 1.5 秒后快照：\(shown ?? [])")
        // 挡板那个任务攥着这条用例的 TestApp：取消之后等它真的结束再走，不然收尾查"TestApp 释放了没有"时它可能还没退完
        blocker.cancel()
        _ = await blocker.result
    }

    /// 守护作者那一层本来要防的：推送叫醒自己读了新的一份并落盘之后，共用读取早先读的一份（号更小）才交到，不该把快照顶回旧的。
    /// 自然的次序要主线程在交来的路上卡住，造不稳；这里按它会交来的样子（早先那一刻读的、带着那一刻的号）直接交给写快照的地方。
    @Test func 审_推送叫醒自己读了新的一份之后_共用读取早先读的一份才交到_快照不回到旧的() async throws {
        _ = try await services.store.createCard(body: "起点")
        let earlierVersion = services.store.commits
        let earlier = try await CueReading.Read.read(from: services.store, widget: true)
        _ = try await services.store.createCard(body: "乙")
        try await services.snapshots.writeSnapshots()
        try await services.snapshots.write(earlier, version: earlierVersion)
        let shown = Snapshots.read(DefaultProjectSnapshot.self, from: snapshots)?.cards.map(\.title)
        #expect(shown?.first == "乙", "\(shown ?? [])")
    }

    nonisolated final class Gate: Sendable {
        private let state = Mutex((entered: false, held: false))
        private let release = DispatchSemaphore(value: 0)

        var entered: Bool { state.withLock(\.entered) }

        func hold() {
            let first = state.withLock { s -> Bool in
                guard !s.entered else { return false }
                s.entered = true
                s.held = true
                return true
            }
            if first { release.wait() }
        }

        func open() {
            if state.withLock({ s -> Bool in defer { s.held = false }; return s.held }) { release.signal() }
        }
    }
}
#endif
