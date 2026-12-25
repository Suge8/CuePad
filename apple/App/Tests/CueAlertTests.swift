#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// Cue 说了要紧的话，值班的这台 Mac 提醒他。
@MainActor @Suite(.releasesLibraries)
struct CueAlertTests {
    /// 第一条停在系统问通知权限那里，直到 `allow`
    private final class AskingNotifier: CueNotifying {
        private(set) var posted: [String] = []
        private(set) var asking = false
        private var allowed: CheckedContinuation<Void, Never>?

        func post(_ message: UUID, title: String, body: String) async {
            if posted.isEmpty, !asking {
                asking = true
                await withCheckedContinuation { allowed = $0 }
            }
            posted.append(body)
        }

        func allow() {
            allowed?.resume()
            allowed = nil
        }
    }

    @Test func 系统在问通知权限时他不在_这期间说的急话_答完之后照样提醒() async throws {
        let notifier = AskingNotifier()
        let app = TestApp(cue: CueDependencies(launch: { _, _ in nil }, helper: URL(filePath: "/usr/bin/true"), notifier: notifier))
        let store = app.services.store, cue = app.services.cue
        try await app.offersPi()
        try await store.enableCue(on: TestApp.hostID, moving: true)
        let duty = Task { try await cue.follow() }, alerting = Task { try await cue.followNotifications() }
        try await eventually("值班") { cue.onDuty }

        try await store.addCueMessage(.cue, text: "发布卡住了", urgent: true)
        try await eventually("在问权限") { notifier.asking }
        try await store.addCueMessage(.cue, text: "密钥要过期了", urgent: true)
        await quietPeriod(.milliseconds(300))
        for index in 0..<25 { try await store.addCueMessage(.note, text: "记一笔 \(index)") }
        await quietPeriod(.milliseconds(300))
        notifier.allow()

        try? await eventually("两句都提醒了") { notifier.posted.count == 2 }
        #expect(notifier.posted.count == 2 && notifier.posted.last?.contains("密钥要过期了") == true, "提醒过的：\(notifier.posted)")
        alerting.cancel()
        duty.cancel()
        _ = await alerting.result
        _ = await duty.result
    }
}
#endif
