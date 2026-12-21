#if DEBUG
import CueStore
import Foundation

/// `-CuePadApprovals YES`（配 `-CuePadDemo YES -CuePadDemoMac YES`）：approvals 会话像 OpenCode 并发调了两个工具，挂着两条批准；
/// 演示 Mac 一收到答案就把下一条顶上来（同 OpenCode 答过即收起），答完最后一条歇下。每次启动重置到第一条；
/// 问题标识每次启动都换，上次启动答过的不算到这次头上（隔离库跨次留着）。
extension DebugScene {
    private static let approvals = ["bash · rm -rf build/", "bash · git push --force origin main"].enumerated().map { index, command in
        Question(promptID: "approve-\(index + 1)-\(UUID().uuidString)", kind: .select, text: command, options: ["允许", "总是允许", "拒绝"])
    }

    static func seedApprovals(_ store: CueStore) async throws {
        guard args.approvals else { return }
        try await askApproval(approvals[0], store)
    }

    static func nextApproval(after request: DeliveryRequest, _ store: CueStore) async throws {
        guard args.approvals, request.mode == .known(.answer), request.target.ref == "approvals",
              let current = try await store.sessionState("approvals")?.question?.promptID,
              let index = approvals.firstIndex(where: { $0.promptID == current }) else { return }
        try await askApproval(approvals.indices.contains(index + 1) ? approvals[index + 1] : nil, store)
    }

    private static func askApproval(_ question: Question?, _ store: CueStore) async throws {
        _ = try await demoRecorder(store, minInterval: .zero).update(
            sessionID: "approvals", state: question == nil ? .settled : .waitingForUser, detail: question?.text, title: "approvals", directory: "approvals",
            question: question, agent: .opencode)
    }
}
#endif
