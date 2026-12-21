#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import SQLite3
import Testing
@testable import CuePad

/// 审查 #625 末四个提交（21620c311）：共用读取出错时，Mac 上的提示只在手机的岛由这台 Mac 推时才说"手机上的灵动岛不再更新"。
/// 岛由哪台推看 `activityPublisher`（Cue 在哪台 Mac 上）；两台 Mac 时另一台的岛照常更新。
@MainActor
@Suite(.releasesLibraries)
struct ReviewStoppedIslandTests {
    let app = TestApp()
    var services: AppServices { app.services }
    var store: CueStore { services.store }

    @Test(arguments: [true, false])
    func 审_共用读取出错_手机的岛由这台Mac推才说岛停了(thisMacPushes: Bool) async throws {
        _ = try await store.updateCueProfile { $0.hostID = thisMacPushes ? app.hostID : "另一台Mac" }
        try await store.recordActivityDestination(device: "phone", activityID: "A", token: "aa11", environment: "production", startedAt: .now)
        let counting = Task { for await _ in services.cueUpdates() {} }
        defer { counting.cancel() }
        try await eventually("共用读取读到手机的岛") { services.cueFeed.read.activity != nil }

        try exec("ALTER TABLE marks RENAME TO marks_gone")
        _ = try await store.updateCueProfile { $0.name = "阿二" }
        try await eventually("共用读取报出一条") { !services.startupIssues.isEmpty }
        let issue = try #require(services.startupIssues.first)
        #expect(issue.text.contains("灵动岛") == thisMacPushes, "岛由\(thisMacPushes ? "这台" : "另一台") Mac 推，提示：\(issue.text)")

        try exec("ALTER TABLE marks_gone RENAME TO marks")
        services.restart(issue)
        try await eventually("重试后不再报") { services.startupIssues.isEmpty }
    }

    private func exec(_ sql: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(services.location.databaseURL.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 5000)
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }
}
#endif
