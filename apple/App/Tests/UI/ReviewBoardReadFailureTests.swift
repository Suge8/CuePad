#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import SQLite3
import Testing
@testable import CuePad

/// 审查 feat/board-shared-read @ 8dc68ad1c：共用读取出错只报一条，重试后 Cue 页、跟着 Cue 的流接着收。
/// 造一次读库失败：另开一条连接把共用读取要读的 marks 表改名（读到它就报"没有这张表"，不是可重试的那种错），改回来就好。
@MainActor
@Suite(.releasesLibraries)
struct ReviewBoardReadFailureTests {
    let app = TestApp()
    var services: AppServices { app.services }
    var store: CueStore { services.store }

    private func exec(_ sql: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(services.location.databaseURL.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 5000)
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &message) == SQLITE_OK else {
            let text = message.map { String(cString: $0) } ?? "?"
            sqlite3_free(message)
            Issue.record("\(sql)：\(text)")
            throw CocoaError(.fileWriteUnknown)
        }
    }

    private func within(_ seconds: Double, _ condition: () async throws -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try await condition()
    }

    /// 出错：只报一条，Cue 页停在出错前那份；表改回来、点那一条"重试"：Cue 页与跟着 Cue 的流都接着收，流只多收一份。
    @Test func 审读2_共用读取出错只报一条_重试后Cue页与流接着收_各一份() async throws {
        let workspace = Workspace(services: services)
        let following = Task { await workspace.followCue() }
        defer { following.cancel() }
        let names = Names()
        let counting = Task { for await seen in services.cueUpdates() { names.add(seen.read.digest.name) } }
        defer { counting.cancel() }
        _ = try await store.updateCueProfile { $0.name = "阿一" }
        try await eventually("Cue 页换上阿一") { workspace.cue.name == "阿一" }

        try exec("ALTER TABLE marks RENAME TO marks_gone")
        _ = try await store.updateCueProfile { $0.name = "阿二" }
        try await eventually("共用读取报出一条") { !services.startupIssues.isEmpty }
        try await Task.sleep(for: .milliseconds(500))
        #expect(services.startupIssues.count == 1, "报了几条：\(services.startupIssues.map(\.text))")
        let issue = try #require(services.startupIssues.first)
        #expect(issue.restart != nil && issue.text.contains("看板"), "\(issue.text)")
        #expect(workspace.cue.name == "阿一", "出错后 Cue 页：\(workspace.cue.name)")

        try exec("ALTER TABLE marks_gone RENAME TO marks")
        _ = try await store.updateCueProfile { $0.name = "阿三" }
        let before = names.all.filter { $0 == "阿三" }.count
        services.restart(issue)
        #expect(try await within(3) { workspace.cue.name == "阿三" }, "重试后 Cue 页：\(workspace.cue.name)")
        try await Task.sleep(for: .milliseconds(500))
        #expect(names.all.filter { $0 == "阿三" }.count - before >= 1, "流没接着收：\(names.all)")
        #expect(services.startupIssues.isEmpty, "\(services.startupIssues.map(\.text))")
        _ = try await store.updateCueProfile { $0.name = "阿四" }
        #expect(try await within(3) { names.all.last == "阿四" }, "\(names.all)")
        try await Task.sleep(for: .milliseconds(300))
        #expect(names.all.filter { $0 == "阿四" }.count == 1, "重试后同一份收了几次：\(names.all)")
    }

    /// 出错前已换上的那份（阿一）之后，库回到起点那份的样子（名字改回原名）：重试后要换回来，不能停在阿一。
    /// 重起的那次跟随从起点（`start`）比，读出与起点一样就当没变、不交出。
    @Test func 审读2_出错后库回到起点那份_重试后换回来_不停在出错前那份() async throws {
        let workspace = Workspace(services: services)
        let original = workspace.cue.name
        let following = Task { await workspace.followCue() }
        defer { following.cancel() }
        try await Task.sleep(for: .milliseconds(300))
        _ = try await store.updateCueProfile { $0.name = "阿一" }
        try await eventually("Cue 页换上阿一") { workspace.cue.name == "阿一" }

        try exec("ALTER TABLE marks RENAME TO marks_gone")
        _ = try await store.updateCueProfile { $0.name = "阿二" }
        try await eventually("共用读取报出一条") { !services.startupIssues.isEmpty }
        try exec("ALTER TABLE marks_gone RENAME TO marks")
        _ = try await store.updateCueProfile { $0.name = original }
        services.restart(try #require(services.startupIssues.first))
        #expect(try await within(3) { workspace.cue.name == original }, "重试后 Cue 页停在：\(workspace.cue.name)，库里是 \(original)")
    }
}

private final class Names: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    func add(_ name: String) { lock.withLock { names.append(name) } }
    var all: [String] { lock.withLock { names } }
}
#endif
