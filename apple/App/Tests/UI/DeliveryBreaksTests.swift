#if os(macOS)
import CueTestSupport
import Foundation
import Testing
@testable import CuePad
@testable import CueBridge
@testable import CueStore

extension ManualTiming {
    /// 一直拨到这条有结果。等 Agent 回话的时限也会拨过去：要它当场回的不用这个
    func outlast(_ request: DeliveryRequest, in store: CueStore) async throws -> DeliveryRequest {
        let pump = Task { while !Task.isCancelled { if sleeperCount > 0 { advance(.seconds(20)) }; try? await Task.sleep(for: .milliseconds(5)) } }
        defer { pump.cancel() }
        var done: DeliveryRequest?
        try await eventually("请求有结果") {
            done = try await store.deliveryRequest(request.id)
            return done?.isOpen == false
        }
        return try #require(done)
    }
}

/// 一句话从交出到落进会话，在每一段断开：接着自己办完，会话里只有一句，中间不说「送达未确认」。
@MainActor
@Suite(.releasesLibraries)
struct DeliveryBreaksTests {
    private let rig = DeliveryConfirmationTests()

    enum Break: String, CaseIterable, Sendable {
        case reloadedBeforeItLanded = "交出时它正在重新载入扩展，那句丢了"
        case diedBeforeItLanded = "收下后没落进会话就退出了"
        case diedAfterItLanded = "落进会话了，回执没来得及回"
        case appQuitAndAgentLived = "CuePad 重开，会话还开着"
        case appQuitAndAgentDied = "CuePad 重开，会话的进程也没了"
        case appQuitAfterItLanded = "CuePad 重开前就落进会话了"
    }

    @Test(arguments: Break.allCases)
    func 断在哪一段都自己办完_会话里只有一句(at point: Break) async throws {
        let app = TestApp()
        let (target, ext, file) = try await rig.session(app)
        let sessionID = target.sessionID, cwd = app.directory.path, text = "上线，按你推荐的做"
        ext.onCommand = { [weak ext] _, command in
            guard command["t"] as? String == "send" else { return ["ok": true] }
            if [.diedAfterItLanded, .appQuitAfterItLanded].contains(point) {
                try? DeliveryConfirmationTests.write([SessionMessage(text: text, deliveryID: command["deliveryId"] as? String)], session: sessionID, cwd: cwd, to: file)
            }
            switch point {
            case .reloadedBeforeItLanded: ext?.closeAfterReply(bye: "reload")
            case .diedBeforeItLanded, .diedAfterItLanded: ext?.closeAfterReply(bye: "quit")
            case .appQuitAndAgentLived, .appQuitAndAgentDied, .appQuitAfterItLanded: break
            }
            return nil
        }
        defer { ext.close(bye: "quit"); app.host.extensions[sessionID]?.close(bye: "quit") }
        let request = try await rig.say(text, to: target, in: app)
        let store = app.services.store
        let seen = Task { () -> Set<String> in
            var seen: Set<String> = []
            for try await status in store.observe({ try $0.deliveryRequest(request.id)?.status.rawValue }) {
                if let status { seen.insert(status) }
                if status == "succeeded" { break }
            }
            return seen
        }
        try await app.services.executor.start()
        try await eventually("Agent 收到了") { ext.messages.count == 1 }
        if point.rawValue.hasPrefix("CuePad 重开") {
            await app.services.executor.beginStop()()
            seen.cancel()
            if point == .appQuitAndAgentDied { ext.close(bye: "quit") }
            if point == .appQuitAndAgentLived { try DeliveryConfirmationTests.write([], session: sessionID, cwd: cwd, to: file) }
            let services = app.relaunch()
            services.start()
            if point == .appQuitAndAgentLived {
                // 它忙完手上的才把那句落下
                try DeliveryConfirmationTests.write(ext.messages, session: sessionID, cwd: cwd, to: file)
            }
        }
        let done = try await app.services.store.outcome(of: request)
        #expect(done.status == .known(.succeeded))
        #expect(try await app.services.store.chatMessages(of: sessionID).map(\.text) == [text])
        let digest = try await SessionDigest.read(target.id, sessionID: sessionID, from: app.services.store)
        #expect(Chat.outgoing(digest.deliveries, messages: digest.messages).isEmpty, "气泡回到它原来的位置")
        if !point.rawValue.hasPrefix("CuePad 重开") {
            let statuses = try await seen.value
            #expect(statuses.isDisjoint(with: ["unconfirmed", "not_delivered"]), "\(statuses)")
        }
        await app.services.executor.beginStop()()
    }

    @Test func 还没落进会话他就让它休眠_不为这句再叫醒它() async throws {
        let app = TestApp()
        let (target, ext, _) = try await rig.session(app)
        ext.onCommand = { [weak ext] _, command in
            if command["t"] as? String == "end" { ext?.closeAfterReply(bye: "quit") }
            return command["t"] as? String == "send" ? nil : ["ok": true]
        }
        defer { ext.close(bye: "quit") }
        let request = try await rig.say("先放着", to: target, in: app)
        try await app.services.executor.start()
        try await eventually("Agent 收到了") { ext.messages.count == 1 }
        let ending = Task { await Workspace(services: app.services).end(target) }
        let done = try await app.services.store.outcome(of: request)
        #expect(done.reason == DeliveryPreparation.abandoned)
        await ending.value
        #expect(app.host.calls.isEmpty)
        await app.services.executor.beginStop()()
    }

    enum Leftover: String, CaseIterable, Sendable {
        case landed = "其实在会话里"
        case saidAgain = "他后来重发过，送到了"
        case passed = "后来说的别的送到了"
        case lost = "会话里没有，后来也没再说"
    }

    /// 旧版本留在「送达未确认」上的：CuePad 重开时对账，不再交，也不留在那儿。
    @Test(arguments: Leftover.allCases)
    func 早先卡在未确认上的_重开时自己对账(_ kind: Leftover) async throws {
        let app = TestApp()
        let (target, ext, file) = try await rig.session(app)
        defer { ext.close(bye: "quit") }
        let stuck = try await rig.say("上线，按你推荐的做", to: target, in: app), id = stuck.id.uuidString
        try RawDB(app.services.location.databaseURL).exec("""
            UPDATE deliveryRequests SET status = 'unconfirmed', handledBy = '\(TestApp.hostID)', completedAt = createdAt, deadlineAt = createdAt
            """)
        let messages: [SessionMessage] = switch kind {
        case .landed: [SessionMessage(text: "上线，按你推荐的做", deliveryID: id)]
        case .saidAgain, .passed: [SessionMessage(text: kind == .saidAgain ? "上线，按你推荐的做" : "先别上线", deliveryID: UUID().uuidString)]
        case .lost: []
        }
        if kind == .saidAgain || kind == .passed {
            let later = try await app.services.store.requestDelivery(messages[0].text, to: target.target, on: TestApp.hostID, id: UUID(uuidString: messages[0].deliveryID!)!)
            try RawDB(app.services.location.databaseURL).exec(
                "UPDATE deliveryRequests SET status = 'confirming', handledBy = '\(TestApp.hostID)', createdAt = createdAt + 5000 WHERE id = '\(later.id.uuidString.lowercased())'")
        }
        try DeliveryConfirmationTests.write(messages, session: target.sessionID, cwd: app.directory.path, to: file)
        let services = app.relaunch(), store = services.store
        services.start()
        try await eventually("对完账") { try await store.deliveryRequest(stuck.id)?.status != .known(.unconfirmed) }
        let settled = try await store.deliveryRequest(stuck.id)
        switch kind {
        case .landed: #expect(settled?.status == .known(.succeeded))
        case .saidAgain: #expect(settled == nil, "重发的那句已经送到，旧的收走")
        case .passed: #expect(settled?.reason == DeliveryRequest.passedReason)
        case .lost: #expect(settled?.reason == DeliveryRequest.lostReason)
        }
        #expect(ext.messages.isEmpty, "早先的话不再交")
        await services.executor.beginStop()()
    }
}
#endif
