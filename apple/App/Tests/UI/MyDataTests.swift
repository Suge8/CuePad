import CloudKit
import CueStore
import CueText
@testable import CueSync
import CueTestSupport
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import CuePad

/// 设置里"我的数据"：导出全部内容、删除全部数据。都是会丢数据的路径，按用户走的那一下从头到尾验。
@Suite(.releasesLibraries)
struct MyDataTests {
    @Test func 导出全部内容_每个项目一个文件夹_任务是勾选清单_灵感是Markdown_附件是原文件() async throws {
        let app = TestApp()
        let (store, workspace) = (app.services.store, Workspace(services: app.services))
        let project = try await store.createProject(name: "发布", color: "#000000")
        try await store.updateProject(project.id) { $0.intro = "这周把 0.9 发出去" }
        let task = try await store.createTask("写发布说明\n中英文各一份", in: project.id)
        let step = try await store.createTask("截图", under: task.id)
        _ = try await store.completeTask(step.id)
        let fixed = try await store.createTask("修崩溃", in: project.id)
        _ = try await store.completeTask(fixed.id)
        let picture = try Self.png()
        let image = try store.files.store(picture)
        let quote = app.directory.appending(path: "报价单 v2.pdf")
        try Data("%PDF-1.4 报价".utf8).write(to: quote)
        let file = try store.files.store(fileAt: quote)
        let lost = String(repeating: "a", count: AttachmentKey.hashLength) + ".png"
        _ = try await workspace.createCard(
            body: "落地页的首屏\n\n\(CueFormat.imageMarkup(key: image))\n\(CueFormat.fileMarkup(key: file, name: "报价单 v2.pdf"))\n\(CueFormat.imageMarkup(key: lost))",
            in: project.id)
        let trashed = try await workspace.createCard(body: "扔掉的念头", in: project.id)
        _ = try await store.trashCard(trashed.id)
        _ = try await store.noteCueLine("回复要短", source: .you)

        let target = app.directory.appending(path: "Exports", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let outcome = try await app.services.exportLibrary(into: target)

        #expect(outcome.missing == 1, "不在本机、也取不到的附件照实报出来")
        #expect(outcome.folder.lastPathComponent.hasPrefix("CuePad "))
        let root = outcome.folder, attachments = String(localized: "所有附件")
        let folder = root.appending(path: "发布")
        #expect(try Self.read(folder.appending(path: String(localized: "简介") + ".md")).contains("这周把 0.9 发出去"))
        let tasks = try Self.read(folder.appending(path: String(localized: "任务") + ".md"))
        #expect(tasks.contains("写发布说明\n\n  中英文各一份\n\n  - [x] 截图"), "子任务缩进在它下面，正文接在标题后")
        #expect(tasks.contains("- [x] 修崩溃"))
        let ideas = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: String(localized: "灵感")).path)
        #expect(ideas == ["落地页的首屏.md"], "回收站里的不导出")
        let idea = try Self.read(folder.appending(path: String(localized: "灵感")).appending(path: "落地页的首屏.md"))
        #expect(idea.hasPrefix("---\ncreated: "))
        let imageName = try #require(FileManager.default.contentsOfDirectory(atPath: root.appending(path: attachments).path).first { $0.hasSuffix(".png") })
        #expect(idea.contains("![](../../\(attachments)/\(imageName))"))
        #expect(idea.contains("[报价单 v2.pdf](<../../\(attachments)/报价单 v2.pdf>)"), "带空格的路径包进尖括号")
        #expect(!idea.contains(CueFormat.scheme), "不留 CuePad 自己的链接")
        #expect(try Data(contentsOf: root.appending(path: attachments).appending(path: imageName)) == picture, "附件是原文件")
        #expect(try Data(contentsOf: root.appending(path: attachments).appending(path: "报价单 v2.pdf")) == Data("%PDF-1.4 报价".utf8))
        #expect(try Self.read(root.appending(path: "Cue").appending(path: String(localized: "记忆") + ".md")).contains("- 回复要短"))
    }

    #if os(iOS)
    @Test func 设置页滚到底点删除_确认的几颗钮当场都露在底栏上面() async throws {
        try ShownWindow.readsElements(true)
        defer { try? ShownWindow.readsElements(false) }
        let app = TestApp()
        let workspace = Workspace(services: app.services)
        workspace.setLayout(.narrow)
        workspace.path = [.settings]
        let shown = try ShownWindow(NarrowRoot().panelHost().modifier(PaletteProvider()).environment(workspace).environment(app.services))
        defer { shown.close() }
        try await eventually("设置页出来") { shown.button("删除…") != nil }
        try shown.scrollToBottom()

        #expect(try #require(shown.button("删除…")).accessibilityActivate())

        let floor = shown.window.bounds.maxY - shown.window.safeAreaInsets.bottom - NarrowFloor.start
        try await eventually("几颗钮都在底栏淡出的那一截以上") {
            ["先导出…", "取消", "删除全部数据"].allSatisfy { label in
                shown.button(label).map { $0.accessibilityFrame.maxY <= floor + 1 } ?? false
            }
        }
    }
    #endif

    #if os(macOS)
    @Test func 删除全部数据_云端与这台清空_另一台停下等你决定_清空前不传旧数据回去() async throws {
        let (cloud, mac, other) = Self.twoDevices()
        let shared = try await Workspace(services: mac.services).createCard(body: "两台都有的灵感", in: Project.defaultID)
        let image = try mac.services.store.files.store(try Self.png())
        try await Self.converge(mac, other) { try await other.services.store.card(shared.id) != nil }

        try await mac.services.eraseAllData()

        #expect(try await Self.cloudNames(cloud).isDisjoint(with: [Self.name(shared.id)]), "iCloud 里的旧记录删掉了")
        #expect(try await mac.services.store.card(shared.id) == nil)
        #expect(try await mac.services.store.projects().map(\.id) == [Project.defaultID], "这台回到刚装好的样子")
        #expect(mac.services.store.files.fileURL(for: image) == nil, "附件也删了")

        try await eventually("另一台停下等决定") {
            await other.services.syncing.syncNow()
            return other.services.syncing.state.status == .needsDecision(.cloudDataReset)
        }
        #expect(try await other.services.store.card(shared.id) != nil, "另一台不自己清空")
        try await other.services.store.updateCard(shared.id) { $0.body = "另一台后来改的" }
        let later = try await Workspace(services: other.services).createCard(body: "决定之前记的", in: Project.defaultID)
        await other.services.upload(shared.id, later.id)
        await other.services.syncing.syncNow()
        #expect(try await Self.cloudNames(cloud).isDisjoint(with: [Self.name(shared.id), Self.name(later.id)]), "决定之前一条都不传回去")

        try await other.services.resolveSync(.eraseLocal)
        #expect(try await other.services.store.card(shared.id) == nil)
        #expect(try await other.services.store.card(later.id) == nil)
        try await eventually("跟着清空后照常同步") { other.services.syncing.state.status == .idle }
        #expect(try await Self.cloudNames(cloud).isDisjoint(with: [Self.name(shared.id), Self.name(later.id)]))
    }

    @Test func 误删了全部数据_另一台选把它那份传回去_删的那台重新收到() async throws {
        let (_, mac, other) = Self.twoDevices()
        let shared = try await Workspace(services: mac.services).createCard(body: "误删前的灵感", in: Project.defaultID)
        try await Self.converge(mac, other) { try await other.services.store.card(shared.id) != nil }

        try await mac.services.eraseAllData()
        try await eventually("另一台停下等决定") {
            await other.services.syncing.syncNow()
            return other.services.syncing.state.status == .needsDecision(.cloudDataReset)
        }
        try await other.services.resolveSync(.uploadLocal)
        try await Self.converge(mac, other) { try await mac.services.store.card(shared.id)?.body == "误删前的灵感" }
    }

    @Test func 另一台正同步着_删除后它改的旧记录不会当新记录传进新区() async throws {
        let (cloud, mac, other) = Self.twoDevices()
        let shared = try await Workspace(services: mac.services).createCard(body: "两台都有的灵感", in: Project.defaultID)
        try await Self.converge(mac, other) { try await other.services.store.card(shared.id) != nil }

        try await mac.services.eraseAllData()
        let fresh = try await Workspace(services: mac.services).createCard(body: "删完新记的", in: Project.defaultID)
        try await eventually("删的那台重建了区、照常传") { try await Self.cloudNames(cloud).contains(Self.name(fresh.id)) }

        // 另一台还没拉过：改一下那条旧的、直接发
        try await other.services.store.updateCard(shared.id) { $0.body = "另一台后来改的" }
        await other.services.upload(shared.id)
        try await eventually("另一台认出区换了、停下") {
            await other.services.upload(shared.id)
            return other.services.syncing.state.status == .needsDecision(.cloudDataReset)
        }
        #expect(try await !Self.cloudNames(cloud).contains(Self.name(shared.id)), "旧记录没被当成新的传进去")
    }

    @Test func 连不上iCloud时删除_什么都不删() async throws {
        let (cloud, mac, other) = Self.twoDevices()
        let shared = try await Workspace(services: mac.services).createCard(body: "留着的灵感", in: Project.defaultID)
        try await Self.converge(mac, other) { try await other.services.store.card(shared.id) != nil }

        await cloud.setUploadsFail(true)
        await #expect(throws: (any Error).self) { try await mac.services.eraseAllData() }
        #expect(try await mac.services.store.card(shared.id) != nil, "云端没删成就不动这台")
        #expect(try await Self.cloudNames(cloud).contains(Self.name(shared.id)))
    }

    @Test func 删iCloud时断在半路_如实说可能删了_这台没动_再点一次接着删完() async throws {
        let (cloud, mac, other) = Self.twoDevices()
        let shared = try await Workspace(services: mac.services).createCard(body: "删到一半的灵感", in: Project.defaultID)
        try await Self.converge(mac, other) { try await other.services.store.card(shared.id) != nil }

        await cloud.setLosesEraseReply(true)
        let cut = await #expect(throws: EraseInterrupted.self) { try await mac.services.eraseAllData() }
        #expect(try await !Self.cloudNames(cloud).contains(Self.name(shared.id)), "云端其实已经删了")
        #expect(!AppServices.eraseFailure(try #require(cut)).contains("什么都没删"))
        #expect(try await mac.services.store.card(shared.id) != nil)
        try await eventually("这台认出云端清空了、停下，不把旧的传回去") {
            await mac.services.syncing.syncNow()
            return mac.services.syncing.state.status == .needsDecision(.cloudDataReset)
        }

        await cloud.setLosesEraseReply(false)
        try await mac.services.eraseAllData()
        #expect(try await mac.services.store.card(shared.id) == nil)
        #expect(mac.services.libraryWork == nil)
    }

    private static func twoDevices() -> (SimulatedCloud, TestApp, TestApp) {
        let cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)])
        let mac = TestApp(sync: .built { CloudSync(store: $0) { cloud } })
        let other = TestApp(sync: .built { CloudSync(store: $0) { cloud } }, host: "mac-other")
        for side in [mac, other] { side.services.startSync() }
        return (cloud, mac, other)
    }

    private static func converge(_ apps: TestApp..., until done: () async throws -> Bool) async throws {
        try await eventually("两台同步到") {
            for app in apps { await app.services.syncing.syncNow() }
            return try await done()
        }
    }

    /// 同步区此刻有的记录（删了又建的，只算建起之后的）。
    private static func cloudNames(_ cloud: SimulatedCloud) async throws -> Set<String> {
        do {
            return Set(try await cloud.changes(since: nil, keys: []).modifications.map(\.recordID.recordName))
        } catch let error as CKError where error.code == .zoneNotFound {
            return []
        }
    }
    #endif

    private static func name(_ id: UUID) -> String { id.uuidString.lowercased() }

    private static func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    private static func png() throws -> Data {
        let context = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
