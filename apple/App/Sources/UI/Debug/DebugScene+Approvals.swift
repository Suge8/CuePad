#if DEBUG
import CueStore
import Foundation

/// `-CuePadApprovals YES`（配 `-CuePadDemo YES -CuePadDemoMac YES`）：approvals 会话像 OpenCode 并发调了两个工具，挂着两条批准；
/// 演示 Mac 一收到答案就把下一条顶上来（同 OpenCode 答过即收起），答完最后一条歇下。每次启动重置到第一条；
/// 问题标识每次启动都换，上次启动答过的不算到这次头上（隔离库跨次留着）。第一条带着"后面还有 1 条"（`Question.behind`）。
/// `-CuePadApprovalsDelay <秒>`：会话先干这么久的活才问第一条（录窗口在后台时批准冒出来）；
/// `-CuePadApprovalsGap <秒>`：答完第一条，这一轮跑一下工具就做完，过这么久开新的一轮再问第二条（录隔一阵再来的一问）。
extension DebugScene {
    private static let approvals = ["bash · rm -rf build/", "bash · git push --force origin main"].enumerated().map { index, command in
        var question = Question(promptID: "approve-\(index + 1)-\(UUID().uuidString)", kind: .select, text: command, options: ["允许", "总是允许", "拒绝"])
        question.behind = index == 0 ? 1 : nil
        return question
    }

    static func seedApprovals(_ store: CueStore) async throws {
        guard args.approvals else { return }
        guard args.approvalsDelay > 0 else { return try await askApproval(approvals[0], store) }
        try await work(.thinking, newTurn: true, store)
        Task { await running("演示批准晚到") {
            try await Task.sleep(for: .seconds(args.approvalsDelay))
            try await askApproval(approvals[0], store)
        } }
    }

    static func nextApproval(after request: DeliveryRequest, _ store: CueStore) async throws {
        guard args.approvals, request.mode == .known(.answer), request.target.ref == "approvals",
              let current = try await store.sessionState("approvals")?.question?.promptID,
              let index = approvals.firstIndex(where: { $0.promptID == current }) else { return }
        let next = approvals.indices.contains(index + 1) ? approvals[index + 1] : nil
        guard args.approvalsGap > 0, let next else { return try await askApproval(next, store) }
        try await work(.tool, newTurn: false, store)
        Task { await running("演示隔一阵再问") {
            try await Task.sleep(for: .seconds(2))
            try await work(.settled, newTurn: false, store)
            try await Task.sleep(for: .seconds(args.approvalsGap))
            try await work(.thinking, newTurn: true, store)
            try await askApproval(next, store)
        } }
    }

    private static func work(_ state: WorkState, newTurn: Bool, _ store: CueStore) async throws {
        _ = try await demoRecorder(store, minInterval: .zero).update(
            sessionID: "approvals", state: state, title: "approvals", directory: "approvals", turnStartedAt: newTurn ? .now : nil, agent: .opencode)
    }

    private static func askApproval(_ question: Question?, _ store: CueStore) async throws {
        _ = try await demoRecorder(store, minInterval: .zero).update(
            sessionID: "approvals", state: question == nil ? .settled : .waitingForUser, detail: question?.text, title: "approvals", directory: "approvals",
            question: question, agent: .opencode)
    }
}
#endif
