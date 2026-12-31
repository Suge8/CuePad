#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

extension RealClaudeHostTests {
    /// 没登录也收下了那句（在它的对话里），会话停在登录上：登录好了接着做，不叫他重发。
    @Test func aSignedOutHostedSessionTakesTheMessageAndStopsAtTheSignIn() async throws {
        try await ClaudeTestbed.run(signedIn: false) { testbed in
            let commands = testbed.work.appending(path: ".claude/commands", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: commands, withIntermediateDirectories: true)
            try "---\ndescription: Say hello\n---\nReply with exactly HELLO.\n".write(to: commands.appending(path: "hello.md"), atomically: true, encoding: .utf8)
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            #expect(testbed.bridge.session(id: id)?.commands.contains { $0.name == "hello" } == true)

            try await testbed.bridge.command("/rename 未登录也能改名", opener: TurnOpener(delivery: UUID(), cue: false), in: id)
            #expect(testbed.bridge.session(id: id)?.displayName == "未登录也能改名")
            #expect(testbed.bridge.session(id: id)?.turnOpener == nil, "改名不开轮")
            try await testbed.bridge.command("/hello", opener: TurnOpener(delivery: UUID(), cue: true), in: id)
            let said = UUID()
            try await testbed.bridge.send(SessionMessage(text: "只回复 OK", deliveryID: said.uuidString, policy: .cue), to: id)
            #expect(testbed.bridge.session(id: id)?.turnOpener?.delivery == said)
            let file = try #require(testbed.bridge.session(id: id)?.sessionFile)
            #expect(try String(contentsOf: file, encoding: .utf8).contains("只回复 OK"))
            #expect(testbed.bridge.session(id: id)?.fault?.kind == .login)
        }
    }
}
#endif
