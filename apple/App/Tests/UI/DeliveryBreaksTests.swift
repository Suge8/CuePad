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

    enum HostedBreak: String, CaseIterable, Sendable {
        case died = "没读到就退出了"
        case appQuitBeforeItAnswered = "交到一半、它还没回，CuePad 重开"
        case appQuitBeforeItRead = "交话途中 CuePad 重开，它没读到"
        case appQuitAfterItRead = "交话途中 CuePad 重开，它读到了"
    }

    /// 进程归 CuePad 管的那几家（这里是 Claude Code）：CuePad 一退它就退，没读到的以同一个编号再交
    @Test(arguments: HostedBreak.allCases)
    func 托管的那家断了也自己办完_会话里只有一句(at point: HostedBreak) async throws {
        let app = TestApp()
        try await app.connect(.claudeCode)
        app.services.start()
        let id = app.claude.host("hosted", state: .settled, cwd: app.directory.path)
        try await app.runtimeRecorder(on: TestApp.hostID).update(sessionID: "hosted", state: .settled, agent: .claudeCode)
        let target = try #require(try await app.services.store.allSessionStates().first)
        app.claude.unread = true
        app.claude.silent = point == .appQuitBeforeItAnswered
        let request = try await rig.say("接着做", to: target, in: app)
        try await app.services.executor.start()
        try await eventually("它收下了") { app.claude.messages.count == 1 }
        await quietPeriod(.milliseconds(300))
        #expect(app.claude.messages.count == 1)
        if point == .appQuitAfterItRead { try app.claude.read(app.claude.messages[0], in: id) }
        if point != .died { await app.services.executor.beginStop()() }
        (app.claude.unread, app.claude.silent) = (false, false)
        app.claude.quit(id)
        if point != .died { app.relaunch().start() }
        let store = app.services.store, done = try await store.outcome(of: request)
        #expect(done.status == .known(.succeeded), "\(done.reason?.text ?? "")")
        #expect(try await store.chatMessages(of: "hosted").map(\.text) == ["接着做"])
        #expect(app.claude.messages.map(\.deliveryID) == Array(repeating: request.id.uuidString, count: point == .appQuitAfterItRead ? 1 : 2))
        await app.services.executor.beginStop()()
    }

    /// Cue 的话并进在跑的一轮，会话收下、还没读到就退出了：读到才算送到，没读到的再交一次
    @Test func Cue并进去的话没读到会话就退出了_接着再交一次() async throws {
        let app = TestApp(), store = app.services.store
        let (target, ext, _) = try await rig.session(app)
        ext.setState(["kind": "thinking"])
        try await eventually("在跑") { app.bridge.session(id: ext.id)?.state == .thinking }
        let request = try await store.requestDelivery("顺便看下日志", to: target.target, on: TestApp.hostID, cue: true)
        try await app.services.executor.start()
        try await eventually("收下了") { ext.messages.count == 1 }
        await quietPeriod(.milliseconds(300))
        #expect(try await store.deliveryRequest(request.id)?.status == .known(.confirming), "收下不算读到")
        ext.close(bye: "quit")
        defer { app.host.extensions[target.sessionID]?.close(bye: "quit") }
        #expect(try await store.outcome(of: request).status == .known(.succeeded))
        #expect(try await store.chatMessages(of: target.sessionID).map(\.text) == ["顺便看下日志"])
        await app.services.executor.beginStop()()
    }

    /// 见过它开跑、记录里却没有的，重开对账也不改判成没送到
    @Test func 可能已经动手的那句_重开之后还是由他决定() async throws {
        let app = TestApp()
        let (target, ext, _) = try await rig.session(app)
        defer { ext.close(bye: "quit") }
        let stuck = try await rig.say("上线", to: target, in: app)
        try RawDB(app.services.location.databaseURL).exec("""
            UPDATE deliveryRequests SET status = 'unconfirmed', failure = '\(DeliveryRequest.startedReason.stored)', handledBy = '\(TestApp.hostID)', completedAt = createdAt, deadlineAt = createdAt
            """)
        let services = app.relaunch(), store = services.store
        try await services.executor.start()
        await quietPeriod(.seconds(1))
        let settled = try #require(try await store.deliveryRequest(stuck.id))
        #expect(settled.status == .known(.unconfirmed) && settled.reason == DeliveryRequest.startedReason)
        #expect(ext.messages.isEmpty, "不再交")
        await services.executor.beginStop()()
    }

    enum Leftover: String, CaseIterable, Sendable {
        case landed = "其实在会话里"
        case saidTwice = "一样的话他说了两遍，只有后一句送到了"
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
        case .saidTwice, .passed: [SessionMessage(text: kind == .saidTwice ? "上线，按你推荐的做" : "先别上线", deliveryID: UUID().uuidString)]
        case .lost: []
        }
        if kind == .saidTwice || kind == .passed {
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
        case .saidTwice, .passed: #expect(settled?.reason == DeliveryRequest.passedReason)
        case .lost: #expect(settled?.reason == DeliveryRequest.lostReason)
        }
        #expect(ext.messages.isEmpty, "早先的话不再交")
        await services.executor.beginStop()()
    }
}
#endif
