#if os(macOS)
import CueStore
import Foundation

/// 托管的 Claude Code 收下的一句话或一条斜杠命令送没送达（Claude Code 2.1.317 实测）：交出时带着 `uuid`（投送请求 id），
/// 它以 `command_lifecycle` 报这一条 queued → started → completed 或 cancelled。模型干起活（`ClaudeHostedSession.working`；压缩是 `status` 的 compacting）、
/// completed、cancelled 都是收下了：开始后被停下的，与没登录、额度用完这些出错收尾的，那句都已经在它的对话里（断在哪由 `Fault` 说，好了接着做，不叫他重发）；
/// 等不到（`AgentTimeouts.reply`）与进程退出是未确认。
@MainActor
final class ClaudeDelivery {
    private let verdicts = PendingReplies<String, Void>(timeout: AgentTimeouts.reply, timeoutError: BridgeError.ackTimeout)
    private var running: String?

    func deliver(_ uuid: String, send: () throws -> Void) async throws {
        try await verdicts.request(uuid.lowercased(), send: send)
    }

    func observe(_ message: JSONValue) {
        switch message["type"]?.string {
        case "command_lifecycle":
            guard let id = message["command_uuid"]?.string?.lowercased() else { return }
            switch message["state"]?.string {
            case "started": running = id
            case "completed", "cancelled": settle(id)
            default: break
            }
        case "system" where message["subtype"]?.string == "status" && message["status"]?.string == "compacting":
            replying()
        default:
            break
        }
    }

    func replying() {
        if let running { settle(running) }
    }

    func close() { verdicts.closeAll(BridgeError.sessionEnded) }

    private func settle(_ id: String) {
        verdicts.resolve(id, with: .success(()))
        if running == id { running = nil }
    }
}
#endif
