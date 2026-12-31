#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 在手机上重新登录 Mac 上的 Agent。命令行印的字是真的那几家照抄的（2026-12-31：Claude Code、Codex 0.172、Grok 1.0.122）。
@Suite(.releasesLibraries)
struct AwayLoginTests {
    let app = TestApp()
    var services: AppServices { app.services }

    @Test func Claude_登录页给手机打开_贴回来的码错了能重来_对了就登好() async throws {
        try app.install(.claudeCode, script: """
            [ "$1 $2" = "auth login" ] || { echo 2.1.400; exit 0; }
            echo 'Opening browser to sign in…'
            echo "If the browser didn't open, visit:"
            echo 'https://claude.ai/oauth/authorize?code=true&state=abc'
            printf 'Paste code here if prompted > '
            read code
            [ "$code" = 'good#abc' ] && exit 0
            echo "Couldn't log in: That code wasn't accepted."
            exit 1
            """)
        try await services.executor.start()
        let claude = Fault.Source(agent: .claudeCode, provider: "claude")
        let page = LoginPage(url: URL(string: "https://claude.ai/oauth/authorize?code=true&state=abc")!, code: .returned)

        #expect(try await services.requestLogin(claude, on: TestApp.hostID) == page)
        await #expect(throws: SendError.notDelivered("登录码无效或已过期")) { try await services.requestLogin(claude, code: "old#abc", on: TestApp.hostID) }
        #expect(try await services.requestLogin(claude, on: TestApp.hostID) == page)
        #expect(try await services.requestLogin(claude, code: " good#abc\n", on: TestApp.hostID) == nil)
    }

    @Test(arguments: [
        (AgentKind.codex, #"printf '1. Open this link in your browser and sign in to your account\n   \033[94mhttps://auth.openai.com/codex/device\033[0m\n\n2. Enter this one-time code \033[90m(expires in 15 minutes)\033[0m\n   \033[94mWLE5-J13HS\033[0m\n\n'"#,
         "https://auth.openai.com/codex/device", "WLE5-J13HS"),
        (.grok, #"printf '\nTo sign in, open this URL in your browser:\n\n  https://accounts.x.ai/oauth2/device?user_code=47BS-HRJ5\n\nConfirm this code in your browser:\n\n  47BS-HRJ5\n\n' >&2"#,
         "https://accounts.x.ai/oauth2/device?user_code=47BS-HRJ5", "47BS-HRJ5"),
    ])
    func 设备码登录的_手机上看得到码与登录页(agent: AgentKind, prints: String, url: String, code: String) async throws {
        try app.install(agent, script: "[ \"$1\" = login ] || { echo 1.0.200; exit 0; }\n\(prints)\nexec sleep 1")
        try await services.executor.start()

        let page = try await services.requestLogin(Fault.Source(agent: agent, provider: agent.rawValue), on: TestApp.hostID)

        #expect(page == LoginPage(url: try #require(URL(string: url)), code: .shown(code)))
    }
}
#endif
