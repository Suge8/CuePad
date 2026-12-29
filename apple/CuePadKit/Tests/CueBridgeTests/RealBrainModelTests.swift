#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

/// 选的模型用不了时各家报什么（钉住版本的真 Agent + 假提供方），值班据此决定换大脑、改回设置还是照出错答他：
/// 就地换到不存在的模型、用它起大脑、回合里提供方报错，三种时机。
@MainActor
@Suite(RealAgents.tiered)
struct RealBrainModelTests {
    private static let missing: [AgentKind: String] = [
        .pi: "fake/no-such-model", .codex: "no-such-model", .claudeCode: "no-such-model",
        .opencode: AgentKind.opencode.modelRef(ModelKey(provider: OpenCodeSandbox.fake, id: "no-such-model")),
        .grok: "no-such-model", .dsh: "deepseek-official/no-such-model",
    ]

    /// 提供方的真实报错（出处在 ErrorSummaryTests），模型名换成这次请求的模型；`refused`：值班该不该当成这个模型用不了
    private static let providerErrors: [(name: String, status: Int, refused: Bool, text: @Sendable (String) -> String)] = [
        ("OpenAI 强度取值", 400, false, { "Unsupported value: 'minimal' is not supported with the '\($0)' model. Supported values are: 'low', 'medium', and 'high'." }),
        ("xAI 参数", 400, false, { "Model \($0) does not support parameter reasoningEffort." }),
        ("Anthropic 输出上限", 400, false, { "max_tokens: 200000 > 8192, which is the maximum allowed number of output tokens for \($0)" }),
        ("LiteLLM 上下文超长", 400, false, {
            "litellm.ContextWindowExceededError: litellm.BadRequestError: ContextWindowExceededError: This model's maximum context length is 28384 tokens. Received Model Group=\($0)"
        }),
        ("DeepSeek 不点名的模型不存在", 400, true, { _ in "Model Not Exist" }),
        ("OpenAI 模型不存在", 404, true, { "The model `\($0)` does not exist or you do not have access to it." }),
        ("OpenRouter 没有端点", 404, true, { "No endpoints found for \($0)." }),
        ("OpenRouter 不点名的没有端点", 404, false, { _ in "No endpoints found for this model." }),
        ("Fireworks 不点名的模型不在", 404, true, { _ in "Model not found, inaccessible, and/or not deployed" }),
        ("另一个模型不在（构造：网关上没有辅助模型）", 404, false, { _ in "Model not found: claude-3-5-haiku-20241022" }),
    ]

    @Test(arguments: RealAgents.kinds) func 回合里只有模型本身用不了才算_就地换不认_起大脑不认或回合里报不存在(_ runtime: AgentKind) async throws {
        try RealAgents.require(runtime)
        let absent = try #require(Self.missing[runtime])
        let rig = try await RealBrainTests.Rig(runtime)
        let configured = try #require(rig.configuredModel)
        for (index, item) in Self.providerErrors.enumerated() {
            let marker = "CASE\(index)X"
            rig.model?.on({ $0.prompt.contains(marker) }) { request in .fail(item.text(request.model), status: item.status) }
            let before = rig.events.count
            try await rig.brain.send("\(marker) say hi")
            try await rig.finished(index + 1)
            let failures = rig.events.dropFirst(before).compactMap { event -> String? in if case .failed(let text) = event { text } else { nil } }
            // Grok 上下文超长时自己压缩、留着原话接着答，不报错（1.0.122 实测）
            if runtime == .grok, item.name == "LiteLLM 上下文超长" {
                #expect(failures.isEmpty, "\(failures)")
                continue
            }
            #expect(!failures.isEmpty, "\(item.name)：没报出错 \(rig.events.dropFirst(before))")
            // Claude Code 把提供方的每个 404 都报成 "issue with the selected model (X)"，分不出是不是这个模型的事，只能照它说的办
            let refused = item.refused || runtime == .claudeCode && item.status == 404
            for failure in failures {
                #expect(ErrorSummary(failure).refuses(model: configured) == refused, "\(item.name)（设置 \(configured)）：\(failure)")
            }
        }

        let switched = await #expect(throws: HostedSessionError.self) { try await rig.brain.configure(model: absent, effort: nil) }
        #expect(switched.map { if case .rejected = $0 { true } else { false } } == true, "就地换到 \(absent)：\(String(describing: switched))")
        await rig.brain.stop()()
        try await rig.sandbox?.stop()

        let fresh: RealBrainTests.Rig
        do { fresh = try await RealBrainTests.Rig(runtime, model: absent) } catch {
            guard case HostedSessionError.modelUnusable = error else { Issue.record("用 \(absent) 起大脑：\(error)"); return }
            return
        }
        fresh.model?.on({ $0.model.contains("no-such-model") }) { request in
            .fail("The model `\(request.model)` does not exist or you do not have access to it.", status: 404)
        }
        try await fresh.brain.send("hello")
        try await fresh.finished()
        #expect(!fresh.failures.isEmpty && fresh.failures.allSatisfy { ErrorSummary($0).refuses(model: absent) }, "用 \(absent) 起的大脑：\(fresh.events)")
        await fresh.brain.stop()()
        try await fresh.sandbox?.stop()
    }

    /// Codex 起大脑时什么模型都收，就地换只认它起时读的模型表：表外而提供方认的模型就地换报不认（值班据此换个大脑用它），用它起的大脑能用
    @Test func Codex表外而提供方认的模型_起得来_就地换报不认() async throws {
        try RealAgents.require(.codex)
        let rig = try await RealBrainTests.Rig(.codex, model: "review-custom-model")
        try await rig.brain.send("Reply with the single word OK.")
        try await rig.finished()
        #expect(rig.failures == [] && rig.request("Reply with the single word OK.")?.model == "review-custom-model", "\(rig.events)")
        let switched = await #expect(throws: HostedSessionError.self) { try await rig.brain.configure(model: "review-custom-model-2", effort: nil) }
        #expect(switched.map { if case .rejected = $0 { true } else { false } } == true, "\(String(describing: switched))")
        await rig.brain.stop()()
    }

    /// OpenCode 起大脑时现读模型表：表外的模型就是这家不认，算模型用不了（值班改回）
    @Test func OpenCode表外的模型起大脑_算模型用不了() async throws {
        try RealAgents.require(.opencode)
        let thrown = await #expect(throws: HostedSessionError.self) {
            let rig = try await RealBrainTests.Rig(.opencode, model: AgentKind.opencode.modelRef(ModelKey(provider: OpenCodeSandbox.fake, id: "not-listed")))
            await rig.brain.stop()()
            try await rig.sandbox?.stop()
        }
        #expect(thrown.map { if case .modelUnusable = $0 { true } else { false } } == true, "\(String(describing: thrown))")
    }
}
#endif
