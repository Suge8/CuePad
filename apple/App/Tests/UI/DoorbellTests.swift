#if os(macOS)
import CloudKit
@testable import CueStore
@testable import CueSync
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

@MainActor
@Suite(.releasesLibraries, .enabled(if: PinnedAgent.bun.uncovered == nil, Comment(rawValue: PinnedAgent.bun.uncovered ?? "")))
struct DoorbellTests {
    @Test func 一台记下的另一台当场拉到_门铃断了重连后补按() async throws {
        let relay = try await RelayServer()
        let phoneLink = try await RelayLink(to: relay)
        let cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)])
        let phone = try await joined(cloud, phoneLink.endpoint, host: "mac-phone"), mac = try await joined(cloud, relay.endpoint)

        let first = try await Workspace(services: phone.services).createCard(body: "手机上记的", in: Project.defaultID)
        try await eventually("Mac 听到门铃拉到") { try await mac.services.store.card(first.id) != nil }

        phoneLink.cut()
        try await eventually("手机知道断了") { phone.services.relay?.isLive == false }
        let second = try await Workspace(services: phone.services).createCard(body: "断着时记的", in: Project.defaultID)
        try await eventually("传进 iCloud") { await cloud.saved.contains(second.id.uuidString.lowercased()) }
        #expect(try await mac.services.store.card(second.id) == nil)
        #expect(mac.services.relay?.isLive == true)
        phoneLink.restore()
        try await eventually("手机连回来补按，Mac 拉到") { try await mac.services.store.card(second.id) != nil }
    }

    /// 没人按节奏拉（钟不走）：对方写的只能靠门铃到。删的那台删完重新入过房（手机退到后台再回来、Mac 睡醒），会再去 iCloud 核对密钥。
    @Test(arguments: [SyncResolution.uploadLocal, .eraseLocal])
    func 一台删除全部数据_另一台当场停下_选完之后两台写的照样当场到对方(_ resolution: SyncResolution) async throws {
        let relay = try await RelayServer(), link = try await RelayLink(to: relay)
        let cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)])
        let eraser = try await joined(cloud, link.endpoint, host: "mac-phone"), other = try await joined(cloud, relay.endpoint)
        let shared = try await card(on: eraser, "两台都有的")
        try await eventually("另一台拉到") { try await other.services.store.card(shared) != nil }

        try await eraser.services.eraseAllData(eraser.services.eraseScope)
        try await eventually("另一台当场停下等决定") { other.services.syncing.state.status == .needsDecision(.cloudDataReset) }
        link.cut()
        try await eventually("删的那台断了") { eraser.services.relay?.isLive == false }
        link.restore()
        try await eventually("又入了房") { eraser.services.relay?.isLive == true }
        try await other.services.resolveSync(resolution)

        let theirs = try await card(on: other, "另一台之后记的")
        try await eventually("删的那台当场拉到") { try await eraser.services.store.card(theirs) != nil }
        let mine = try await card(on: eraser, "删的那台之后记的")
        try await eventually("另一台当场拉到") { try await other.services.store.card(mine) != nil }
    }

    /// 密钥也没了，选完的那台换到新房间；另一台还连着旧房间，得先听到再停下问。
    @Test func iCloud设置里整个删掉_只在一台上选完_没人碰的那台也当场停下() async throws {
        let relay = try await RelayServer(), cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)])
        let chosen = try await joined(cloud, relay.endpoint, host: "mac-phone"), untouched = try await joined(cloud, relay.endpoint)
        let shared = try await card(on: chosen, "两台都有的")
        try await eventually("另一台拉到") { try await untouched.services.store.card(shared) != nil }
        try await cloud.deleteZones([CloudSync.zoneID, RelaySecret.recordID.zoneID])
        await chosen.services.syncing.syncNow()
        try await eventually("停下等决定") { chosen.services.syncing.state.status == .needsDecision(.cloudDataReset) }

        try await chosen.services.resolveSync(.eraseLocal)
        try await eventually("没人碰的那台当场停下") { untouched.services.syncing.state.status == .needsDecision(.cloudDataReset) }
    }

    /// 门铃没听到系统说账号变了（手机退到后台时换的）：还在上一个账号的房间里。
    @Test func 账号换了只清这台_清完另一台写的当场到() async throws {
        let relay = try await RelayServer()
        let (cloud, accountChanges) = (SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)]), NotificationCenter())
        let switched = try await joined(cloud, relay.endpoint, host: "mac-phone", accountChanges)
        await cloud.signIn("另一个账号")
        let other = try await joined(cloud, relay.endpoint)
        accountChanges.post(name: .CKAccountChanged, object: nil)
        try await eventually("停下等决定") { switched.services.syncing.state.status == .needsDecision(.accountSwitched) }

        try await switched.services.eraseAllData(switched.services.eraseScope)
        let theirs = try await card(on: other, "另一台之后记的")
        try await eventually("清过的那台当场拉到") { try await switched.services.store.card(theirs) != nil }
    }

    /// 入了房的一台；钟不走，没人按节奏拉。
    private func joined(_ cloud: SimulatedCloud, _ endpoint: URL, host: String = "mac-test", _ accountChanges: NotificationCenter = NotificationCenter()) async throws -> TestApp {
        let app = TestApp(sync: .built({ CloudSync(store: $0, accountChanges: accountChanges) { cloud } }, relay: endpoint), timing: ManualTiming().timing, host: host)
        app.services.startSync()
        app.services.startRelay()
        try await eventually("入房") { app.services.relay?.isLive == true }
        return app
    }

    private func card(on app: TestApp, _ body: String) async throws -> UUID {
        try await Workspace(services: app.services).createCard(body: body, in: Project.defaultID).id
    }
}

@Suite(.enabled(if: PinnedAgent.bun.uncovered == nil, Comment(rawValue: PinnedAgent.bun.uncovered ?? "")))
struct RelayTypesTests {
    @Test func 中转按钉住的_bun_的类型声明严格通过() async throws {
        try PinnedAgent.bun.require()
        let modules = PinnedAgent.bun.bin.deletingLastPathComponent().appending(path: "node_modules")
        let config: [String: Any] = [
            "compilerOptions": [
                "target": "ESNext", "module": "Preserve", "moduleResolution": "bundler", "lib": ["ESNext"],
                "strict": true, "noEmit": true, "skipLibCheck": true, "types": ["bun-types"], "typeRoots": [modules.path],
            ],
            "include": [RelayServer.source.appending(path: "*.ts").path],
        ]
        let project = FileManager.default.temporaryDirectory.appending(path: "relay-tsconfig-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: config).write(to: project)
        defer { try? FileManager.default.removeItem(at: project) }

        let process = Process()
        process.executableURL = PinnedAgent.bun.executable
        process.arguments = [modules.appending(path: "typescript/bin/tsc").path, "-p", project.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let exit = try ProcessExit(launching: process)
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(await exit.value == 0, "tsc:\n\(text)")
    }
}
#endif
