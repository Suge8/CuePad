#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Synchronization
import Testing
@testable import CuePad

/// 审查 feat/board-shared-read：共用的那一次读取（`SessionFeed.Page`）与画面对不对得上。
/// 钟是真的走、能整体拨快的那种（同改了系统时间、换到东边的时区）：读取的到期计时按真实时长睡。
@MainActor
@Suite(.releasesLibraries)
struct ReviewBoardReadTests {
    nonisolated final class ShiftedClock: Sendable {
        let offset = Mutex<TimeInterval>(0)
        var timing: Timing {
            Timing(now: { [self] in Date().addingTimeInterval(self.offset.withLock { $0 }) }, sleep: { try await Task.sleep(for: $0) })
        }
        /// 把钟拨到 `date`（之后照常走）
        func set(_ date: Date) { offset.withLock { $0 = date.timeIntervalSince(Date()) } }
    }

    let clock: ShiftedClock
    let app: TestApp
    var services: AppServices { app.services }
    var store: CueStore { services.store }

    init() {
        let clock = ShiftedClock()
        self.clock = clock
        app = TestApp(timing: clock.timing)
    }

    /// 等到条件成立，最多 `seconds` 秒；交回成不成立（预期会红的那几条不等满 `conditionBudget`）。
    func within(_ seconds: Double, _ condition: () async throws -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try await condition()
    }

    var board: TaskBoard { services.sessionFeed.board }

    // MARK: Cue 的读出交给哪一处

    /// iPad 开两个窗口：每个窗口一个工作区、各跟着 Cue。库里 Cue 改了名，两个窗口的 Cue（名字、页头、底栏的个数都出自它）都要换上。
    @Test func 审读_两个窗口各跟着Cue_库里改了Cue的名字_两个窗口都换上() async throws {
        let first = Workspace(services: services), second = Workspace(services: services)
        let a = Task { await first.followCue() }
        let b = Task { await second.followCue() }
        defer { a.cancel(); b.cancel() }
        try await Task.sleep(for: .milliseconds(300))
        _ = try await store.updateCueProfile { $0.name = "阿审" }
        try await eventually("第二个窗口的 Cue 换上新名字") { second.cue.name == "阿审" }
        #expect(try await within(3) { first.cue.name == "阿审" }, "第一个窗口的 Cue 停在旧名字：\(first.cue.name)")
    }

    /// 第二个窗口关掉（它的工作区不跟了）：剩下那个窗口的 Cue 仍跟着库。
    @Test func 审读_第二个窗口关掉之后_剩下那个窗口的Cue仍跟着库() async throws {
        let first = Workspace(services: services)
        let a = Task { await first.followCue() }
        defer { a.cancel() }
        try await Task.sleep(for: .milliseconds(300))
        let second = Workspace(services: services)
        let b = Task { await second.followCue() }
        try await Task.sleep(for: .milliseconds(300))
        await b.stop()
        _ = try await store.updateCueProfile { $0.name = "阿审" }
        #expect(try await within(3) { first.cue.name == "阿审" }, "剩下那个窗口的 Cue 停在旧名字：\(first.cue.name)")
    }

    // MARK: 日终

    /// App 开着跨过零点、库里什么都没变：今天做完的挪进"更早做完的"（读取在零点到期，自己重读）。
    @Test func 审读_开着跨过零点_库没变_今天做完的挪进更早() async throws {
        let midnight = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!
        clock.set(midnight.addingTimeInterval(-2))
        let project = try await store.createProject(name: "圆桌", color: "#000000").id
        let task = try await store.createTask("修发言乱序", in: project)
        try await store.setStatus(task.id, .done)
        services.startSessionFeed()
        try await eventually("看板上是今天做完的") { board.done.map(\.id) == [task.id] && board.count(.done) == 1 }
        try await eventually("过了零点挪进更早做完的") { board.done.isEmpty && board.count(.done) == 0 && board.doneDays.past == 1 }
        let earlier = try await TaskBoard.earlierItems(from: store, in: nil)
        #expect(earlier.map(\.id) == [task.id], "展开的列表与个数对不上：\(earlier.map(\.id))")
    }

    /// 钟一下拨过了零点（改了系统时间、换到东边的时区），系统报换了一天（`NSCalendarDayChanged`）：看板翻到新的一天，
    /// 不等原定的零点计时睡满、也不等库下一次有变化。主干上看板在这个通知上重读（`onDayChange`）。
    @Test func 审读_钟拨过了零点_系统报换日_今天做完的挪进更早() async throws {
        let project = try await store.createProject(name: "圆桌", color: "#000000").id
        let task = try await store.createTask("修发言乱序", in: project)
        try await store.setStatus(task.id, .done)
        services.startSessionFeed()
        try await eventually("看板上是今天做完的") { board.done.map(\.id) == [task.id] }

        let midnight = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!
        clock.set(midnight.addingTimeInterval(60))
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        let flipped = try await within(3) { board.done.isEmpty && board.doneDays.past == 1 }
        #expect(flipped, "换了一天，看板仍把昨天做完的摆在今天：done \(board.done.map(\.id)) 更早 \(board.doneDays.past)")

        _ = try await store.createProject(name: "别的", color: "#111111")
        try await eventually("库一有变化就翻过来") { board.done.isEmpty && board.doneDays.past == 1 }
    }

    // MARK: 更早做完的

    /// 做完的数在它做完那天：置顶的、收进归档的都还算，又打开的不算。列表里置顶的在最前、归档的收走。
    @Test func 审读_做完的算在那一天_归档了也算_列表里收走() async throws {
        let project = try await store.createProject(name: "圆桌", color: "#000000").id
        clock.set(Date().addingTimeInterval(-2 * 86_400))
        var old: [Card] = []
        for name in ["一", "二", "三", "四", "五"] {
            let task = try await store.createTask(name, in: project)
            try await store.setStatus(task.id, .done)
            old.append(task)
        }
        clock.set(Date())
        try await store.setStatus(old[0].id, .todo)
        try await store.updateCard(old[1].id) { $0.isPinned = true }
        try await store.archive(old[4].id)
        services.startSessionFeed()
        try await eventually("看板读到") { board.todo.contains { $0.id == old[0].id } }
        let earlier = try await TaskBoard.earlierItems(from: store, in: nil)
        #expect(Set(earlier.map(\.id)) == [old[2].id, old[3].id], "展开 \(earlier.map(\.task.body))")
        #expect(board.doneDays.past == 4, "重开的那件不算，其余四件都是那天做完的：\(board.doneDays.past)")
        #expect(board.done.map(\.id) == [old[1].id], "置顶的在做完那一列：\(board.done.map(\.task.body))")
        #expect(board.count(.done) == 0, "两天前做完的置顶着，算成了今天做完的")
        let scoped = try await TaskBoard.earlierItems(from: store, in: project)
        #expect(scoped.count == 2 && board.only(project).doneDays.past == 4)

        let today = try await store.createTask("今天的", in: project)
        try await store.setStatus(today.id, .done)
        try await store.archive(today.id)
        try await eventually("归档了，今天仍是一件") { board.count(.done) == 1 && !board.done.contains { $0.id == today.id } }
        try await store.unarchive(today.id)
        try await eventually("取回来，回到墙上，仍是一件") { board.count(.done) == 1 && board.done.contains { $0.id == today.id } }
    }
}
#endif
