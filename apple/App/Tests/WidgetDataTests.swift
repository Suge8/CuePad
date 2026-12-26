import CueStore
import CueSync
import Foundation
import SQLite3
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct WidgetDataTests {
    let app = TestApp()
    var services: AppServices { app.services }
    var snapshots: URL { services.location.snapshotsDirectory }

    @Test func 默认项目快照按最近修改排最多五张_带名字总数与首行标题() async throws {
        for index in 1...7 {
            _ = try await services.store.createCard(body: "卡片 \(index)\n后面的行")
            try await Task.sleep(for: .milliseconds(2))
        }
        _ = try await services.store.createCard(body: "![](cuepad://file/\(String(repeating: "a", count: 64)))")
        let project = try await services.store.createProject(name: "P", color: "#000000")
        _ = try await services.store.createCard(in: project.id, body: "不在默认项目")

        try await services.snapshots.writeSnapshots()

        let home = try #require(Snapshots.read(DefaultProjectSnapshot.self, from: snapshots))
        #expect(home.name == "默认")
        #expect(home.total == 8)
        #expect(home.cards.count == 5)
        #expect(home.cards.first?.title == "", "刚建的纯图片卡最新，没有文字标题")
        #expect(home.cards.dropFirst().map(\.title) == ["卡片 7", "卡片 6", "卡片 5", "卡片 4"])
    }

    #if os(iOS)
    @Test func 资料库变化后快照自动更新() async throws {
        services.startSnapshots()

        _ = try await services.store.createProject(name: "新项目", color: "#abcdef")
        _ = try await services.store.createCard(body: "默认项目里的")

        try await eventually("快照里有新项目与默认项目里的灵感") {
            Snapshots.read(ProjectsSnapshot.self, from: snapshots)?.projects.map(\.name).contains("新项目") == true
                && Snapshots.read(DefaultProjectSnapshot.self, from: snapshots)?.cards.map(\.title) == ["默认项目里的"]
        }
    }

    /// 共用读取出错停着时，网络通断让钟面变了、叫醒小组件这一路：它用交来的那份，不另读库，不另报停；点那一条"重试"后小组件接着更新。
    /// 造一次读库失败：另开一条连接把小组件与共用读取都读的 projects 表改名，改回来就好。
    @Test func 共用读取出错时钟面变了_小组件不另报停_重试后接着更新() async throws {
        services.startSnapshots()
        _ = try await services.store.createCard(body: "出错前")
        try await eventually("快照里有出错前") { Snapshots.read(DefaultProjectSnapshot.self, from: snapshots)?.cards.map(\.title) == ["出错前"] }

        try exec("ALTER TABLE projects RENAME TO projects_gone")
        _ = try await services.store.updateCueProfile { $0.name = "阿二" }
        try await eventually("共用读取报出一条") { !services.startupIssues.isEmpty }
        services.speechClock.follow(SyncState(status: services.speech.reachableSince == nil ? .idle : .offline, issues: []))
        try await Task.sleep(for: .milliseconds(500))
        #expect(services.startupIssues.map(\.text).count == 1, "\(services.startupIssues.map(\.text))")

        try exec("ALTER TABLE projects_gone RENAME TO projects")
        services.restart(try #require(services.startupIssues.first))
        _ = try await services.store.createCard(body: "重试后")
        try await eventually("重试后快照接着更新") { Snapshots.read(DefaultProjectSnapshot.self, from: snapshots)?.cards.first?.title == "重试后" }
        #expect(services.startupIssues.isEmpty, "\(services.startupIssues.map(\.text))")
    }

    private func exec(_ sql: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(services.location.databaseURL.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 5000)
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }
    #endif

    @Test func 进入后台前先跑完登记的落盘_再刷新快照() async throws {
        let store = services.store
        services.addBackgroundFlush {
            try? await Task.sleep(for: .milliseconds(50))
            _ = try? await store.createCard(body: "刚写的")
        }
        let removed = services.addBackgroundFlush { _ = try? await store.createCard(body: "已注销") }
        services.removeBackgroundFlush(removed)

        await services.prepareForBackground()

        #expect(Snapshots.read(DefaultProjectSnapshot.self, from: snapshots)?.cards.map(\.title) == ["刚写的"])
    }

    @Test(arguments: [
        ("cuepad://speak", DeepLink.speak),
        ("cuepad://project/6f0c1a7e-0000-4000-8000-000000000002", DeepLink.project(UUID(uuidString: "6f0c1a7e-0000-4000-8000-000000000002")!)),
        ("cuepad://card/6f0c1a7e-0000-4000-8000-000000000003", DeepLink.card(UUID(uuidString: "6f0c1a7e-0000-4000-8000-000000000003")!)),
        ("cuepad://cue", DeepLink.cue), ("cuepad://cue/said", DeepLink.cueSaid),
        ("cuepad://session/6f0c1a7e-0000-4000-8000-000000000004", DeepLink.session(UUID(uuidString: "6f0c1a7e-0000-4000-8000-000000000004")!)),
        ("https://example.com", nil), ("cuepad://unknown", nil), ("cuepad://project/not-a-uuid", nil), ("cuepad://project", nil), ("cuepad://capture", nil),
    ] as [(String, DeepLink?)])
    func 深链接解析与生成互逆_不认识的忽略(text: String, link: DeepLink?) {
        let url = URL(string: text)!
        #expect(DeepLink(url: url) == link)
        if let link { #expect(link.url == url) }
        services.handle(url: url)
        #expect(services.pendingDeepLink == link)
    }
}
