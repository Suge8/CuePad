#if os(macOS)
import CueAgent
import CueStore
import Foundation

public struct CueBrainConfig: Sendable {
    public let runtime: AgentKind
    public let executable: URL
    public let model: String?
    public let effort: ThinkingLevel?
    public let fast: Bool
    public let systemPrompt: String
    public let workingDirectory: URL
    /// 起 CuePad 工具服务的命令行；空着就一样工具都没有，读文件也不行（只问一句的小会话，`ask`）
    public let mcp: [String]
    public let environment: [String: String]
    public let timing: Timing

    public init(
        runtime: AgentKind, executable: URL, model: String?, effort: ThinkingLevel?, fast: Bool = false, systemPrompt: String,
        workingDirectory: URL, mcp: [String], environment: [String: String], timing: Timing = .system
    ) {
        self.runtime = runtime
        self.executable = executable
        self.model = model
        self.effort = effort
        self.fast = fast
        self.systemPrompt = systemPrompt
        self.workingDirectory = workingDirectory
        self.mcp = mcp
        self.environment = environment
        self.timing = timing
    }
}

/// 一轮进行中再 `send` 的话多半并进这一轮，赶上这一轮收尾就另起一轮：哪一轮接走了它只看 `received`。
/// 子代理与嵌套的工具调用、子代理说的话不报。
/// Cue 的工具服务在班次中途没了：之后调它的工具时各家在工具结果里报的（实测 Pi 1.5.0、Codex 0.167.0、OpenCode 2.2.6、Claude Code 2.1.318）。
/// Pi 是随包的 cue-tools.ts 带上 `marker` 的那两句（标记经环境变量交给它，只此一份）；Codex 报这个 MCP 服务的传输断了；
/// OpenCode 把这个服务的工具整个撤掉，报没有这个工具；Claude Code 自己重起服务、照常调到，不会走到这里。
public enum CueToolsDown {
    public static let marker = "[cuepad-tools-down]"

    public static func matches(_ result: String) -> Bool {
        result.hasPrefix(marker)
            || result.contains("tool call failed for `\(CueMCPServer.name)/") && result.contains("Transport closed")
            || result.hasPrefix("No tool named \"\(CueMCPServer.toolPrefix(on: .opencode))")
    }
}

public enum TurnEvent: Sendable, Equatable {
    case turnStarted
    case received(UUID)
    /// 他在 CuePad 之外对会话说的一句被它收下（OpenCode 的别的客户端）：会话从这一句起是他的（`HostedTurns`）。
    case saidElsewhere
    case speaking(LiveDraft?)
    /// `compactAt`：这家自己报的压缩线（Claude Code、Codex）；别家的按 `AgentFacts.compactsAt` 算
    case context(used: Int, window: Int?, compactAt: Int? = nil)
    case tool(id: String, name: String, arguments: String)
    case toolDone(id: String, result: String, failed: Bool)
    case turnFinished
    case failed(String)
    case exited(ShownText?)
}

@MainActor
public protocol HostedSession: AnyObject {
    var events: AsyncStream<TurnEvent> { get }
    /// 这一家起大脑时明说不认配的模型抛 `HostedSessionError.modelUnusable`（值班据此改回设置）；别的错都算大脑出了问题。
    func start(_ config: CueBrainConfig) async throws
    var seesImages: Bool { get }
    func send(_ text: String, images: [MessageImage], id: UUID) async throws
    func newSession() async throws
    /// 这一家就地换不了这个模型或强度时抛 `HostedSessionError.rejected`（值班换个大脑、用这个设置起，起时再不认才改回）；别的错都算大脑出了问题。
    func configure(model: String?, effort: ThinkingLevel?) async throws
    func stop() -> @concurrent @Sendable () async -> Void
}

public enum HostedSessionError: Error, Equatable {
    case notRunning
    case rejected(String)
    case modelUnusable(String)
    case timedOut
    case exited(ShownText)
}

extension HostedSessionError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notRunning: String(localized: "Cue 未在运行")
        case .rejected(let message): String(localized: "Cue 拒绝了请求：\(message)")
        case .modelUnusable(let message): message
        case .timedOut: String(localized: "Cue 没有及时回应")
        case .exited(let reason): String(localized: "模型意外退出（\(reason.text)）")
        }
    }
}

extension CueBrainConfig {
    func launchEnvironment(adding extra: [String: String] = [:]) -> [String: String] {
        ExecutableLocator(searchDirectories: []).environment(launching: executable, overrides: environment.merging(extra) { $1 })
    }

    /// 问一句就走：起一个不留记录的会话，拿到回答就退。一轮里分几段说的取最后一段。
    @MainActor public func ask(_ text: String, within limit: Duration) async throws -> String {
        let brain = try await startBrain(), timing = timing
        let answer: Result<String, any Error>
        do {
            answer = .success(try await withDeadline(limit, timing: timing, orThrow: HostedSessionError.timedOut) { @MainActor in
                try await brain.send(text, images: [], id: UUID())
                return try await Self.answer(from: brain.events)
            })
        } catch { answer = .failure(error) }
        await brain.stop()()
        return try answer.get()
    }

    private static func answer(from events: AsyncStream<TurnEvent>) async throws -> String {
        var said: String?
        for await event in events {
            switch event {
            case .speaking(let draft?): said = draft.text
            case .failed(let reason): throw HostedSessionError.rejected(reason)
            case .turnFinished: if let said { return said }
            case .exited(let reason): throw reason.map(HostedSessionError.exited) ?? .notRunning
            default: break
            }
        }
        throw HostedSessionError.notRunning
    }

    @MainActor public func startBrain() async throws -> any HostedSession {
        let brain = runtime.facts.brain()
        try await brain.start(self)
        return brain
    }
}
#endif
