#if os(macOS)
import CueBridge
import CueStore
import Foundation

/// 替会话写一行字（起名、做到哪了）：每次起一个没有工具、不留记录的小会话，问一句就退（`CueBrainConfig.ask`）。一次只起一个，后来的排着。
/// 写的不必是会话自己那家：设置里点了谁就由谁写；没点的由会话自己那家、同一家模型里便宜的写，内容不多给一家。
@MainActor
final class LineWriter {
    private let setup: CueKeeper.Setup
    private let settings: AppSettings
    private let ask: (CueBrainConfig, String) async throws -> String
    private var last: Task<Void, Never>?

    init(setup: CueKeeper.Setup, settings: AppSettings, ask: @escaping (CueBrainConfig, String) async throws -> String) {
        self.setup = setup
        self.settings = settings
        self.ask = ask
    }

    func write(_ line: OneLiner, from text: String, for session: CueBridge.Session) async throws -> String {
        let before = last
        let writing = Task {
            await before?.value
            let agent = settings.progress.writer ?? session.agent
            guard let launch = try await setup.launch(agent) else { throw AgentRuntimeError.notInstalled(agent) }
            let model = model(of: agent, listed: launch.agents.first { $0.kind == agent }, for: session)
            let effort = model.flatMap { $0.thinkingLevels.contains { $0 != .off } ? settings.progress.thinking.clamped(to: $0.thinkingLevels) : nil }
            let config = try await setup.brain(agent, launch, model: model.map { agent.modelRef($0.key) }, effort: effort, systemPrompt: line.instructions, tools: nil)
            return try line.cleaned(try await ask(config, text))
        }
        last = Task { _ = try? await writing.value }
        return try await writing.value
    }

    /// 清单以这台 Mac 此刻的为准；清单要开了会话才有的那家（Antigravity）用会话报的。都没有就不点名，由它用自己的缺省模型。
    private func model(of agent: AgentKind, listed: MacAgent?, for session: CueBridge.Session) -> ModelOption? {
        let own = session.agent == agent
        let models = listed?.models.isEmpty == false ? listed!.models : own ? session.availableModels : []
        if agent == settings.progress.writer, let chosen = settings.progress.model, let model = models.option(chosen) { return model }
        return models.small(of: agent, like: own ? session.model : listed?.defaultModel)
    }
}

extension [ModelOption] {
    /// 便宜的那一档。报价的几家挑同一个提供方、同一家模型里最便宜的收费模型：免费的常拿内容去训练、又常被限流，用着收费的就不挑它。
    func small(of agent: AgentKind, like current: ModelOption?) -> ModelOption? {
        if let word = agent.facts.smallModel {
            return first { "\($0.key.id) \($0.name)".localizedCaseInsensitiveContains(word) } ?? current
        }
        guard let current = current.map({ option($0.key) ?? $0 }), let price = current.price, price > 0 else { return current }
        let family = BrandMark.model(current)
        return filter { $0.key.provider == current.key.provider && ($0.price ?? 0) > 0 && BrandMark.model($0) == family }
            .min { $0.price! < $1.price! } ?? current
    }
}
#endif
