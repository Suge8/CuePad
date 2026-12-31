#if os(macOS)
import CueStore
import Foundation

protocol ACPDialect: Sendable {
    var agent: AgentKind { get }
    var arguments: [String] { get }
    func brain(_ config: CueBrainConfig, directory: URL) throws -> ACPBrainSetup
    /// 会话开好后 MCP 服务才连（标准里 `session/new` 回来时已连上）：大脑等它报 `ACPSignal.mcp` 再说第一句话
    var connectsMCPLater: Bool { get }
    /// `session/prompt` 先进 Agent 自己的队列、跑起来时报 `ACPSignal.turnStarted`：报之前不插话（Grok 会把插话先跑成一轮，排到这句前面），等它报了再插
    var queuesPrompts: Bool { get }
    /// 并进在跑的这一轮；这家、这会儿并不进去是 nil。`deliveryID`：谁说的一句，它的会话记录里要认得出，记不下的那家也是 nil
    @MainActor func steer(_ text: String, images: [MessageImage], deliveryID: String?, session: String, on connection: ACPConnection) async throws -> ACPSteer?
    @MainActor func rename(_ name: String, session: String, cwd: URL, on connection: ACPConnection) async throws -> Bool
    func promptMeta(deliveryID: String?) -> JSONValue?
    func signals(_ method: String, _ params: JSONValue) -> [ACPSignal]
    /// 这段 `agent_message_chunk` 是 Agent 自己印的（斜杠命令的结果），不是模型说的
    func prints(_ update: JSONValue) -> Bool
    func tool(_ call: JSONValue) -> (name: String, input: JSONValue)
    /// 做的这一步记成什么（步骤清单、会话条、Cue 的动静）：名字与参数键照各家通用的写法（`Tools.Kind` 认的），批准问题里仍写它自己的工具名（`tool`）
    func step(_ call: JSONValue) -> (name: String, input: JSONValue)
    func toolResult(_ update: JSONValue) -> String
    func window(of model: String, in session: JSONValue) -> Int?
    func acceptsImages(_ agent: JSONValue) -> Bool
    func ask(_ method: String, _ params: JSONValue) -> AgentAsk?
    /// 这家的模型记在哪个号的额度上（`ModelOption.account`，对上 `AccountQuota`）；额度不经 CuePad 的为 nil
    var account: ModelAccount? { get }
}

/// 每一轮自己报的那家（dsh）：在跑的是哪一轮、谁开的都以它报的为准（`ACPSignal.began`、`.rested`），说的话由它当场接手，不用先停下。
/// 别家是标准的：`session/prompt` 交出即开轮、回应时结束，换轮、停下由 `ACPSession` 与 `HostedTurns` 推着走。
protocol ACPTurnReporter: ACPDialect {
    /// 开始办了、记下了才回，那时它那一轮的开始已经报到，带着 `opener`。没收下抛 `BridgeError.refused`，还没轮到就被停下抛 `rejected(.stopped)`，
    /// 在跑的都照旧；开始办了却记不下来抛 `operationStarted`。`answered`：同 `ACPConnection.call`
    @MainActor func say(
        _ blocks: [JSONValue], deliveryID: String?, by opener: TurnOpener?, session: String, on connection: ACPConnection, answered: @escaping @MainActor () -> Void
    ) async throws
    /// 连它派出的一起停下才回
    @MainActor func stop(session: String, on connection: ACPConnection) async throws
}

struct ACPBrainSetup {
    /// 与开会话的（`ACPDialect.arguments`）不同时才有
    var arguments: [String]?
    var environment: [String: String]
    var meta: JSONValue?
}

/// 并进在跑的这一轮的一句插话，这家怎么报它被哪一轮收下（`TurnEvent.received`）：`claim` 是它被收下时这家报的标识（`ACPSignal.claimed`）；
/// 不报的为 nil——这家只报插话搁浅、转成它自己开的一轮（`ACPSignal.stranded`），没搁浅的就是插进的那一轮收下的
struct ACPSteer {
    var claim: String?
}

/// 一个会话的对话原料，按到达先后（`ACPSession.onRecord`）：Agent 报的 `session/update`（载入时的回放也在内）、CuePad 交出的一句（Agent 不回显它）、
/// CuePad 开的一轮的结束。会话不落进可读文件的那家（Antigravity）靠它自己记历史。
enum ACPRecord {
    case update(JSONValue)
    case said([JSONValue], deliveryID: String?)
    case ended(stopped: Bool)
}

enum ACPSignal {
    case turnStarted
    /// 开跑的是哪一句（投送编号），请求模型之前报
    case running(UUID)
    case turnFinished(failure: String?)
    /// 新的一轮开始了，在跑的到此为止、中间不歇下（`ACPTurnReporter`）。哪句话、哪条命令开的，Agent 自己醒来的没有；
    /// `asks`：让模型干活了，不然是条命令，模型还没为它干活
    case began(TurnOpener?, asks: Bool)
    /// 都歇下了；`cut` 是被停下的（`ACPTurnReporter`）
    case rested(failure: String?, cut: Bool)
    case context(used: Int)
    /// 派出了子代理：主会话还没开口，活已经在干
    case dispatched
    case claimed(String)
    /// 插话来不及并进那一轮（它已不再请求模型），Agent 以它们（原话在 `text` 里）自己开了一轮
    case stranded(text: String)
    case mcp(failure: String?)
}

extension ACPDialect {
    var account: ModelAccount? { nil }
    var connectsMCPLater: Bool { false }
    var queuesPrompts: Bool { false }

    @MainActor func steer(
        _ text: String, images: [MessageImage], deliveryID: String?, session: String, on connection: ACPConnection
    ) async throws -> ACPSteer? { nil }

    @MainActor func rename(_ name: String, session: String, cwd: URL, on connection: ACPConnection) async throws -> Bool { false }

    func promptMeta(deliveryID: String?) -> JSONValue? { nil }

    func signals(_ method: String, _ params: JSONValue) -> [ACPSignal] { [] }

    func prints(_ update: JSONValue) -> Bool { false }

    func tool(_ call: JSONValue) -> (name: String, input: JSONValue) { (call["title"]?.string ?? "?", call["rawInput"] ?? [:]) }

    func step(_ call: JSONValue) -> (name: String, input: JSONValue) { tool(call) }

    func toolResult(_ update: JSONValue) -> String { ACPContent.text(update["content"]) }

    func window(of model: String, in session: JSONValue) -> Int? { nil }

    func acceptsImages(_ agent: JSONValue) -> Bool { agent["agentCapabilities"]?["promptCapabilities"]?["image"]?.bool == true }

    func ask(_ method: String, _ params: JSONValue) -> AgentAsk? { nil }
}

enum ACPContent {
    static func prompt(text: String, images: [MessageImage]) -> [JSONValue] {
        let text: [JSONValue] = text.isEmpty ? [] : [["type": "text", "text": .string(text)]]
        return text + images.map { ["type": "image", "mimeType": .string($0.mimeType), "data": .string($0.data.base64EncodedString())] }
    }

    static func text(_ content: JSONValue?) -> String {
        if let text = content?["text"]?.string { return text }
        return (content?.array ?? []).compactMap { $0["content"]?["text"]?.string ?? $0["text"]?.string }.joined(separator: "\n")
    }
}
#endif
