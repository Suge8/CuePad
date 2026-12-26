import CueStore
import CueSync
import Foundation
import SwiftUI
import Testing
import UserNotifications
@testable import CuePad
#if os(iOS)
import ObjectiveC
import UIKit
#endif

@Suite(.releasesLibraries)
struct AlertRoutingTests {
    let app = TestApp()

    private func alertCenter() -> AlertCenter {
        let alerts = AlertCenter()
        alerts.services = app.services
        return alerts
    }

    private func tapped(_ record: UUID) -> [AnyHashable: Any] {
        #if os(iOS)
        payload(subscription: "cuepad.pi.waiting", record: record)
        #else
        AlertRoute.session(AlertTap(kind: .waitingForUser, sessionState: record)).userInfo
        #endif
    }

    private func payload(subscription: String, record: UUID) -> [AnyHashable: Any] {
        [
            "aps": ["alert": ["loc-key": "pi_alert_waiting"]],
            "ck": ["ce": 2, "cid": "iCloud.com.example.cuepad", "nid": "n",
                   "qry": ["dbs": 1, "fo": 1, "rid": record.uuidString.lowercased(), "sid": subscription, "zid": "CuePad",
                           "zoid": "__defaultOwner__"]],
        ]
    }

    @Test func 点Pi通知_打开该会话_别的通知不改去处() async throws {
        try await StateRecorder(store: app.services.store, hostID: "mac-a").update(sessionID: "atlas", state: .settled, title: "atlas")
        let session = try #require(try await app.services.store.allSessionStates().first)
        let alerts = alertCenter()
        let workspace = Workspace(services: app.services)
        let following = Task { await workspace.follow() }
        defer { await following.stop() }
        workspace.show(.project(Project.defaultID))

        alerts.receive(payload(subscription: "somebody.else", record: UUID()))
        #expect(app.services.pendingDeepLink == nil && workspace.mainRoute == .project(Project.defaultID))

        alerts.receive(tapped(session.id))
        try await eventually("打开那个会话") { workspace.shownSessions.contains { $0.id == session.id } }

        #expect(workspace.shownSessions == [ViewerKeeper.Page(id: session.id, sessionID: "atlas")])
        #expect(app.services.pendingDeepLink == nil)
        #if os(iOS)
        #expect(workspace.narrowTab == .cue && workspace.narrowStack(.projects) == [.project(Project.defaultID)], "会话开在 Cue 那一格，项目页留在它自己那一格")
        #endif
    }

    /// 在哪台设备上看过都算（看过随 iCloud 同步）。推送先到、那句话还没同步到这台的留着：他还没看过。
    @Test func 看过的通知收掉_会话的与Cue的都是_没看过的留着() async throws {
        let store = app.services.store
        let read = try await store.addCueMessage(.cue, text: "证书过期了", urgent: true)
        try await store.mark(.cueRead, at: read.createdAt)
        await nextMillisecond()
        let unread = try await store.addCueMessage(.cue, text: "要你续一下", urgent: true)
        try await store.mark(.sessionSeen("atlas"))
        let atlas = SessionState.recordID(sessionID: "atlas"), other = SessionState.recordID(sessionID: "other")
        let delivered = [
            ("看过的 Cue", payload(subscription: "cuepad.cue", record: read.id)), ("没看的 Cue", payload(subscription: "cuepad.cue", record: unread.id)),
            ("还没同步到的 Cue", payload(subscription: "cuepad.cue", record: UUID())),
            ("看过的会话", payload(subscription: "cuepad.pi.waiting", record: atlas)), ("没看的会话", payload(subscription: "cuepad.pi.waiting", record: other)),
        ].map { (id: $0.0, userInfo: $0.1, at: Date.now.addingTimeInterval(-60)) }
        let seen = try await AlertCenter.seen(delivered, in: store)
        #expect(seen == ["看过的 Cue", "看过的会话"])
    }

    #if os(iOS)

    /// 同 Mac：关着的那一类整条不到，连 App 开着时的横幅与声音；另一类照常。Cue 的急事归「等你回答时」。
    @Test func 关了等你回答的提醒_App开着时不弹它的横幅_有新回复的照弹() async throws {
        let store = app.services.store, recorder = StateRecorder(store: store, hostID: "mac-a", bootID: TestBoot.id)
        try await store.recordMacPresence(host: "mac-a", bootID: TestBoot.id) { true }
        try await store.setPushAlerts(.waitingForUser, on: false)
        for id in ["atlas", "bravo"] { try await recorder.update(sessionID: id, state: .thinking, title: id, turnStartedAt: .now) }
        app.services.start()
        let window = try ShownWindow(IOSRoot(services: app.services).environment(alertCenter()))
        defer { window.close() }
        func banner(_ words: String) throws -> Bool { try window.text().filter { $0 != " " }.contains(words) }
        try await eventually("两条都在跑") { app.services.sessionFeed.live.count == 2 }
        await quietPeriod(.milliseconds(500))

        try await recorder.update(sessionID: "atlas", state: .waitingForUser, question: Question(promptID: "p", kind: .confirm, text: "合并吗？"))
        for _ in 0..<6 {
            #expect(try !banner("atlas等你回答"))
            await quietPeriod(.milliseconds(200))
        }
        #expect(await app.services.reach(.cue) == nil, "Cue 的急事同一个开关")

        try await recorder.update(sessionID: "bravo", state: .settled)
        try await store.writeTranscript(SessionTranscript(sessionID: "bravo", messages: [], recap: Recap(lastPrompt: "修首页", lastReply: "修好了", answeredAt: .now)))
        try await eventually("另一类照弹") { try banner("bravo新回复") }

        try await store.setPushAlerts(.waitingForUser, on: true)
        try await recorder.update(sessionID: "atlas", state: .thinking)
        await quietPeriod(.milliseconds(500))
        try await recorder.update(sessionID: "atlas", state: .waitingForUser, question: Question(promptID: "q", kind: .confirm, text: "发布吗？"))
        try await eventually("开回来就照弹") { try banner("atlas等你回答") }
    }

    @Test func 已在看的会话_点它的通知不重复推入() async throws {
        let id = UUID()
        let seed = SessionState(
            id: id, sessionID: "s", hostID: "mac", title: "s", projectID: nil, state: .known(.waitingForUser), detail: nil, folder: nil,
            lastPrompt: nil, lastReply: nil, question: nil, notify: nil, stateSince: .now, busySince: nil, createdAt: .now, modifiedAt: .now)
        let alerts = alertCenter()
        let workspace = Workspace(services: app.services)
        let following = Task { await workspace.follow() }
        defer { await following.stop() }
        workspace.path = [.session(id, seed: Snapshot(unread: SessionDigest(session: seed, project: nil, deliveries: [])))]

        alerts.receive(payload(subscription: "cuepad.pi.waiting", record: id))
        try await eventually("工作区取走了通知") { app.services.pendingDeepLink == nil }

        #expect(workspace.path.count == 1)
    }

    /// 对话藏在举着的那几件后面也挂着、照样排好：露出来停够一会儿才算看过。
    @Test func 举着等你的几件时Cue说的话_翻到对话停够了才算看过() async throws {
        let store = app.services.store
        _ = try await store.updateCueProfile { ($0.hostID, $0.enabledAt) = ("mac-a", .now) }
        let read = try await store.addCueMessage(.cue, text: "旧的那句")
        try await store.mark(.cueRead, at: read.createdAt)
        try await app.runtimeRecorder(on: "mac-a").update(sessionID: "atlas", state: .waitingForUser, title: "atlas", question: Question(promptID: "p", kind: .confirm, text: "合并吗？"))
        app.services.start()
        try await eventually("读到它在等你") { app.services.sessionFeed.board.held.count == 1 }
        try ShownWindow.readsElements(true)
        defer { try? ShownWindow.readsElements(false) }
        let window = try ShownWindow(IOSRoot(services: app.services).environment(alertCenter()).environment(\.scenePhase, .active))
        defer { window.close() }
        try await eventually("Cue 举着那一件") { window.button("看对话") != nil }

        let said = try await store.addCueMessage(.cue, text: "证书过期了")
        try await eventually("看得出有新消息") { window.button("看对话，有新消息") != nil }
        await quietPeriod(CueViewing.dwell * 2)
        #expect(try await store.cueUnread() == [said.id], "举着的时候不算看过")

        #expect(try #require(window.button("看对话，有新消息")).accessibilityActivate())
        try await eventually("对话露出来") { try window.text().contains("证书过期了") }
        #expect(try await store.cueUnread() == [said.id], "刚翻到，还没停够")
        try await eventually("停够了") { try await store.cueUnread().isEmpty }
    }

    /// 系统（UIKit）交来的完成块只能在主线程调用，否则抛异常崩溃（真机点锁屏通知进 App 的崩溃）。
    @Test func 系统回调的完成块在主线程调用() async {
        nonisolated final class Response: NSObject {
            @objc let notification: NSObject
            init(_ userInfo: [AnyHashable: Any]) { notification = Delivered(userInfo) }
        }
        nonisolated final class Delivered: NSObject {
            @objc let request: UNNotificationRequest
            init(_ userInfo: [AnyHashable: Any]) {
                let content = UNMutableNotificationContent()
                content.userInfo = userInfo
                request = UNNotificationRequest(identifier: "t", content: content, trigger: nil)
            }
        }
        typealias Entry = @convention(c) (AnyObject, Selector, UNUserNotificationCenter, UNNotificationResponse, @convention(block) () -> Void) -> Void
        let selector = NSSelectorFromString("userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:")
        let alerts = alertCenter()
        let entry = unsafeBitCast(class_getMethodImplementation(AlertCenter.self, selector), to: Entry.self)
        let response = unsafeBitCast(Response(payload(subscription: "cuepad.pi.waiting", record: UUID())), to: UNNotificationResponse.self)

        let onMain = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            let handler: @convention(block) () -> Void = { done.resume(returning: Thread.isMainThread) }
            entry(alerts, selector, .current(), response, handler)
        }

        #expect(onMain)
        #expect(app.services.pendingDeepLink != nil)
    }

    // MARK: 点通知进会话页

    @Test func 点通知进会话页_对话显示出来() async throws {
        let store = app.services.store
        try await StateRecorder(store: store, hostID: "mac-a").update(sessionID: "atlas", state: .settled, title: "atlas")
        let session = try #require(try await store.allSessionStates().first)
        let said = ChatMessage(sessionID: "atlas", entryID: "u1", seq: 1, role: .user, text: "接口约定改成 v2", at: .now)
        try await store.writeTranscript(SessionTranscript(sessionID: "atlas", messages: [said], recap: Recap(pendingPrompt: said.text)))

        let alerts = alertCenter()
        alerts.receive(payload(subscription: "cuepad.pi.waiting", record: session.id))
        let window = try ShownWindow(IOSRoot(services: app.services).environment(alerts))
        defer { window.close() }

        try await eventually("会话页显示对话") { try window.text().contains("接口约定") }
    }
    #endif
}
