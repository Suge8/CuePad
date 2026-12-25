#if os(macOS)
import CueStore
import CueText
import Foundation

/// 问出来的一家：能用，或为什么用不了。
public enum AgentFinding: Equatable, Sendable {
    case usable(MacAgent)
    case unusable(MacAgentProblem)

    public var agent: MacAgent? { if case .usable(let agent) = self { agent } else { nil } }
    public var problem: MacAgentProblem? { if case .unusable(let problem) = self { problem } else { nil } }
}

struct AgentProbe {
    let paths: AgentPaths
    let locator: ExecutableLocator
    let timing: Timing

    func run(_ kind: AgentKind, _ status: AgentStatus) async -> AgentFinding {
        func unusable(_ reason: MacAgentProblem.Reason) -> AgentFinding { .unusable(MacAgentProblem(kind: kind, reason: reason)) }
        if let reason = Self.absent(kind, status) { return unusable(reason) }
        guard let executable = status.executable else { return unusable(.other(ShownText("没找到它的命令行程序"))) }
        do {
            let agent = try await withDeadline(AgentTimeouts.probe, timing: timing, orThrow: ProbeError.timedOut) { [self] in
                try await kind.facts.probe(executable, self)
            }
            return agent.map(AgentFinding.usable) ?? unusable(.notLoggedIn)
        } catch let error as ProbeError {
            return unusable(.other(ShownText(error)))
        } catch {
            return unusable(.other(ShownText("问不出模型（\(error.localizedDescription.clipped(Self.messageLimit))）")))
        }
    }

    private static let messageLimit = 60

    private static func absent(_ kind: AgentKind, _ status: AgentStatus) -> MacAgentProblem.Reason? {
        switch status.presence {
        case .notFound: .notInstalled
        case .unresponsive: .other(ShownText("问版本没有回应，稍后再试"))
        case .tooOld(let version): .other(ShownText("版本太旧（\(version.description)，要 \(kind.facts.minimumVersion?.description ?? "") 或更新）"))
        case .found: nil
        }
    }

    struct PluginReply: Decodable {
        let cuepadProbe: Models
        struct Models: Decodable {
            let model: ModelOption?
            let models: [ModelOption]
        }

        init?(line: Data) {
            guard let reply = try? JSONDecoder().decode(Self.self, from: line) else { return nil }
            self = reply
        }

        func agent(_ kind: AgentKind) -> MacAgent? {
            cuepadProbe.models.isEmpty ? nil : MacAgent(kind: kind, model: cuepadProbe.model?.key, models: cuepadProbe.models)
        }
    }

    enum ProbeError: ShownError {
        case timedOut
        case noAnswer(status: Int32)
        var shown: String.LocalizationValue {
            switch self {
            case .timedOut: "问不出模型（\(AgentTimeouts.probe.components.seconds) 秒没回答）"
            case .noAnswer(let status): "问不出模型（没报模型就退出了，退出码 \(status)）"
            }
        }
    }
}
#endif
