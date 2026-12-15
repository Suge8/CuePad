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
        let still = ManualTiming()
        let phone = TestApp(sync: .built({ CloudSync(store: $0) { cloud } }, relay: phoneLink.endpoint), timing: still.timing, host: "mac-phone")
        let mac = TestApp(sync: .built({ CloudSync(store: $0) { cloud } }, relay: relay.endpoint), timing: still.timing)
        phone.services.startSync()
        phone.services.startRelay()
        try await eventually("手机入房") { phone.services.relay?.isLive == true }
        mac.services.startSync()
        mac.services.startRelay()
        try await eventually("Mac 入房") { mac.services.relay?.isLive == true }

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
