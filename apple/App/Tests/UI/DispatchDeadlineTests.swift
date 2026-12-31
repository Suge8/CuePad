#if os(macOS)
import CloudKit
@testable import CueStore
@testable import CueSync
import CueTestSupport
import Foundation
import SwiftUI
import Testing
@testable import CuePad

/// 手机与 Mac 经同一个云替身（替身同真服务器，给收下的记录盖 `creationDate`），两边从各自拿到的那条记录推出同一个锚点。
@MainActor
@Suite(.releasesLibraries)
struct DispatchDeadlineTests {
    @Test func 手机离线十五分钟后连上_话照常送到_两端的派发期限是同一个锚点() async throws {
        let clock = ManualTiming()
        let cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)], now: { clock.now })
        let mac = TestApp(sync: .built { CloudSync(store: $0) { cloud } }, timing: clock.timing)
        let phone = TestApp(sync: .built { CloudSync(store: $0) { cloud } }, timing: clock.timing, host: "mac-phone")
        let atlas = try await mac.host.connect("atlas", cwd: "/work/atlas")
        mac.services.startSync()
        try await mac.services.executor.start()
        defer { atlas.close(bye: "quit") }

        let workspace = Workspace(services: phone.services)
        var box = ComposerDraft(text: "离线时写下的")
        let binding = Binding(get: { box }, set: { box = $0 })
        let target = SendTarget(kind: .piSession, name: "atlas", ref: "atlas")
        await workspace.speak(to: .session(target, host: TestApp.hostID, mode: .send, card: nil), from: binding) { $0.stored }.value
        let request = try #require(try await phone.services.store.deliveryRequests().first)
        clock.advance(.seconds(15 * 60))
        let offline = try #require(try await phone.services.store.deliveryRequest(request.id))
        #expect(Said.request(offline).trip(at: .always(at: clock.now)) == .sending)
        #expect(offline.isWithdrawable && offline.serverAt == nil)

        phone.services.startSync()
        await phone.services.syncing.syncNow()
        try await eventually("传到 iCloud") { try await phone.services.store.deliveryRequest(request.id)?.serverAt != nil }
        await mac.services.syncing.syncNow()
        let result = try await mac.services.store.outcome(of: request)
        #expect(result.status == .known(.succeeded))
        #expect(atlas.messages.map(\.text) == ["离线时写下的"])
        let sent = try #require(try await phone.services.store.deliveryRequest(request.id))
        let received = try #require(try await mac.services.store.deliveryRequest(request.id))
        #expect(received.status != .known(.failed))
        let anchor = try #require(sent.serverAt)
        #expect(received.serverAt == anchor)
        #expect(anchor.timeIntervalSince(request.createdAt) > 15 * 60 - 1)
        await mac.services.executor.beginStop()()
    }

    /// 手机连得上 iCloud、按不响门铃，十一分钟后 Mac 才取到：会话没往下说就照送，手机一直是发送中；后面已有新的话就不送、交回给他。
    @Test(arguments: [false, true]) func 门铃没响_晚到的话(movedOn: Bool) async throws {
        let clock = ManualTiming()
        let cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)], now: { clock.now })
        let mac = TestApp(sync: .built { CloudSync(store: $0) { cloud } }, timing: clock.timing)
        let phone = TestApp(sync: .built { CloudSync(store: $0) { cloud } }, timing: clock.timing, host: "mac-phone")
        let atlas = try await mac.host.connect("atlas", cwd: "/work/atlas")
        defer { atlas.close(bye: "quit") }
        let target = SendTarget(kind: .piSession, name: "atlas", ref: "atlas")
        func say(_ text: String, in app: TestApp) async throws -> DeliveryRequest {
            var box = ComposerDraft(text: text)
            await Workspace(services: app.services).speak(to: .session(target, host: TestApp.hostID, mode: .send, card: nil), from: Binding(get: { box }, set: { box = $0 })) { $0.stored }.value
            return try #require(try await app.services.store.deliveryRequests().first)
        }
        phone.services.startSync()
        let request = try await say("就用 B", in: phone)
        try await eventually("传到 iCloud") { try await phone.services.store.deliveryRequest(request.id)?.serverAt != nil }
        try await mac.services.executor.start()
        clock.advance(.seconds(11 * 60))
        if movedOn {
            let later = try await say("还是用 A", in: mac)
            #expect(try await mac.services.store.outcome(of: later).status == .known(.succeeded))
        }
        clock.advance(.seconds(60))
        let waiting = try #require(try await phone.services.store.deliveryRequest(request.id))
        #expect(Speech.trip(waiting, at: .always(at: clock.now)) == .sent, "Mac 没说之前不替它判")

        mac.services.startSync()
        await mac.services.syncing.syncNow()
        try await eventually("取到") { try await mac.services.store.deliveryRequest(request.id) != nil }
        let result = try await mac.services.store.outcome(of: request)
        if movedOn {
            #expect(result.failure == "到得太晚，后面已有新的话，没有发送，可以重发")
            #expect(atlas.messages.map(\.text) == ["还是用 A"])
        } else {
            #expect(result.status == .known(.succeeded))
            #expect(atlas.messages.map(\.text) == ["就用 B"])
        }
        await mac.services.executor.beginStop()()
    }

    @Test func 门铃没响_Mac自己也会来取() async throws {
        let clock = ManualTiming()
        let cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)], now: { clock.now })
        let mac = TestApp(sync: .built { CloudSync(store: $0) { cloud } }, timing: clock.timing)
        let phone = TestApp(sync: .built { CloudSync(store: $0) { cloud } }, timing: clock.timing, host: "mac-phone")
        mac.services.startSync()
        await mac.services.syncing.syncNow()
        phone.services.startSync()
        let request = try await phone.services.store.requestDelivery("就用 B", to: SendTarget(kind: .piSession, name: "atlas", ref: "atlas"), on: TestApp.hostID)
        try await eventually("传到 iCloud") { try await phone.services.store.deliveryRequest(request.id)?.serverAt != nil }
        try await clock.waitForSleeper(until: clock.now.addingTimeInterval(30))
        clock.advance(.seconds(30))
        try await eventually("没人叫，Mac 自己取到") { try await mac.services.store.deliveryRequest(request.id) != nil }
    }
}
#endif
