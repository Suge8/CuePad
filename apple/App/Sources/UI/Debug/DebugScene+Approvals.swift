#if DEBUG
import CueStore
import Foundation

/// `-CuePadApprovals YES`（配 `-CuePadDemo YES -CuePadDemoMac YES`）：approvals 会话像 OpenCode 并发调了两个工具，挂着两条批准；
/// 演示 Mac 一收到答案就把下一条顶上来（同 OpenCode 答过即收起），答完最后一条歇下。每次启动重置到第一条；
/// 问题标识每次启动都换，上次启动答过的不算到这次头上（隔离库跨次留着）。第一条带着"后面还有 1 条"（`Question.behind`）。
/// `-CuePadApprovals one`：只挂一条、后面没有排着的；`text`：一道在回复框里答的文字题；`many`：一道能选几项的题；`always`：Grok 那种只给"总是允许"的一条（字照 CueBridge 的 `PermissionWording` 写，
/// App 在手机上不连 CueBridge，借不来它；那边的说法改了这里跟着改，否则拍出来的不是真的样子）。
/// `-CuePadApprovalsDraft <文字>`：批准出现前回复框里已经写着这句。
/// `-CuePadApprovalsDelay <秒>`：会话先干这么久的活才问第一条（录窗口在后台时批准冒出来）；
/// `-CuePadApprovalsGap <秒>`：答完第一条，这一轮跑一下工具就做完，过这么久开新的一轮再问第二条（录隔一阵再来的一问）；
/// `-CuePadApprovalsRound <秒>`：答完第一条，跑一下工具、模型再回一次（同 Pi：开工时刻跟着这一回变，会话不歇下），过这么久问第二条。
extension DebugScene {
    private static let approvals: [Question] = {
        let id = UUID().uuidString
        switch args.approvals {
        case "one":
            return [Question(promptID: "approve-1-\(id)", kind: .select, text: "bash · rm -rf build/", options: ["允许", "总是允许", "拒绝"])]
        case "text":
            return [Question(promptID: "ask-1-\(id)", kind: .text, text: "这次发版说明写什么？")]
        case "many":
            return [Question(
                promptID: "ask-1-\(id)", kind: .select, text: "发版：这次发版说明里放哪几样？\n更新说明：每条改动一句\n截图：新旧各一张\n演示视频：30 秒以内",
                options: ["更新说明", "截图", "演示视频", "迁移指南"], allowsOther: true, multiple: true)]
        case "always":
            let agent = AgentKind.grok.name
            let text = ["允许 \(agent) 使用 bash？", "\(agent) 没给“只允许这一次”：选“总是允许”，它以后不再问", "rm -rf build/"].joined(separator: "\n")
            return [Question(promptID: "approve-1-\(id)", kind: .select, text: text, options: ["拒绝", "总是允许"])]
        default:
            return ["bash · rm -rf build/", "bash · git push --force origin main"].enumerated().map { index, command in
                var question = Question(promptID: "approve-\(index + 1)-\(id)", kind: .select, text: command, options: ["允许", "总是允许", "拒绝"])
                question.behind = index == 0 ? 1 : nil
                return question
            }
        }
    }()

    static func seedApprovals(_ services: AppServices) async throws {
        guard args.approvals != nil else { return }
        let store = services.store
        if let draft = args.approvalsDraft {
            try await work(.thinking, newTurn: true, store)
            if let session = try await store.sessionState("approvals") { services.settings.setReplyDraft(ComposerDraft(text: draft), for: session.id) }
        }
        guard args.approvalsDelay > 0 else { return try await askApproval(approvals[0], store) }
        try await work(.thinking, newTurn: true, store)
        Task { await running("演示批准晚到") {
            try await Task.sleep(for: .seconds(args.approvalsDelay))
            try await askApproval(approvals[0], store)
        } }
    }

    static func nextApproval(after request: DeliveryRequest, _ store: CueStore) async throws {
        guard args.approvals != nil, request.mode == .known(.answer), request.target.ref == "approvals",
              let current = try await store.sessionState("approvals")?.question?.promptID,
              let index = approvals.firstIndex(where: { $0.promptID == current }) else { return }
        let next = approvals.indices.contains(index + 1) ? approvals[index + 1] : nil
        if args.approvalsRound > 0, let next {
            try await work(.tool, newTurn: false, store)
            Task { await running("演示模型再回一次才问") {
                try await Task.sleep(for: .seconds(1))
                try await work(.thinking, newTurn: true, store)
                try await Task.sleep(for: .seconds(args.approvalsRound))
                try await askApproval(next, store)
            } }
            return
        }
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

    private static var agent: AgentKind { args.approvals == "always" ? .grok : .opencode }

    private static func work(_ state: WorkState, newTurn: Bool, _ store: CueStore) async throws {
        _ = try await demoRecorder(store, minInterval: .zero).update(
            sessionID: "approvals", state: state, title: "approvals", directory: "approvals", turnStartedAt: newTurn ? .now : nil, agent: agent)
    }

    private static func askApproval(_ question: Question?, _ store: CueStore) async throws {
        _ = try await demoRecorder(store, minInterval: .zero).update(
            sessionID: "approvals", state: question == nil ? .settled : .waitingForUser, detail: question?.text, title: "approvals", directory: "approvals",
            question: question, agent: agent)
    }
}
#endif
