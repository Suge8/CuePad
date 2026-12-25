#if os(macOS)
import CueStore
import Foundation
import Testing
@testable import CueBridge

/// ACP 的 Agent 只给“总是允许”、没给“只允许这一次”时用户看到的批准（装着的各家都给 allow_once，真 Agent 走不到这条，照协议的请求喂给它）
struct ACPPermissionTests {
    /// 拒绝排第一个：卡上第一个按钮、Mac 上的数字键 1 拒掉这一次，不假思索的一下不让同类请求以后都不再问
    @Test func anAlwaysOnlyApprovalListsRejectFirstAndItsFirstButtonRejects() throws {
        let params: JSONValue = ["toolCall": ["title": "bash", "rawInput": ["command": "rm -rf build/"]], "options": [
            ["optionId": "always", "kind": "allow_always", "name": "Yes, and don't ask again for bash commands"],
            ["optionId": "no", "kind": "reject_once", "name": "No"],
        ]]
        let ask = AgentAsk.permission(params, agent: .grok, dialect: GrokDialect())
        #expect(ask.question.kind == .known(.select) && ask.question.options == [PermissionWording.reject, PermissionWording.allowAlways])
        guard case .result(let reply) = try #require(ask.answer(.option(ask.question.options[0]))) else { throw Unexpected() }
        #expect(reply == ["outcome": ["outcome": "selected", "optionId": "no"]])
    }

    struct Unexpected: Error {}
}
#endif
