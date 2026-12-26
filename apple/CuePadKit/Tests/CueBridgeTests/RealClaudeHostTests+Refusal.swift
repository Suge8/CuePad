#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

extension RealClaudeHostTests {
    /// #58：没登录的托管 Claude Code 也先报收下（`command_lifecycle` 的 started）再取消。
    @Test func aSignedOutHostedSessionRefusesWithItsOwnReason() async throws {
        try await ClaudeTestbed.run(signedIn: false) { testbed in
            let commands = testbed.work.appending(path: ".claude/commands", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: commands, withIntermediateDirectories: true)
            try "---\ndescription: Say hello\n---\nReply with exactly HELLO.\n".write(to: commands.appending(path: "hello.md"), atomically: true, encoding: .utf8)
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            #expect(testbed.bridge.session(id: id)?.commands.contains { $0.name == "hello" } == true)
            let notLoggedIn = BridgeError.refused("Not logged in · Please run /login")

            try await testbed.bridge.command("/rename 未登录也能改名", opener: TurnOpener(delivery: UUID(), cue: false), in: id)
            #expect(testbed.bridge.session(id: id)?.displayName == "未登录也能改名")
            let hello = TurnOpener(delivery: UUID(), cue: true)
            await #expect(throws: notLoggedIn) { try await testbed.bridge.command("/hello", opener: hello, in: id) }
            #expect(!testbed.log.openers.contains(hello), "它拒收之前也报过在请求模型：那一刻算成开了一轮，卡就挪走了")
            await #expect(throws: notLoggedIn) { try await testbed.bridge.send(SessionMessage(text: "只回复 OK", deliveryID: UUID().uuidString, policy: .cue), to: id) }
            #expect(testbed.bridge.session(id: id)?.turnOpener == nil, "改名不开轮，拒收的话也不算开轮")
        }
    }
}
#endif
