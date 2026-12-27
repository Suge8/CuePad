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
    @MainActor func steer(_ text: String, images: [MessageImage], session: String, on connection: ACPConnection) async throws -> ACPSteer?
    @MainActor func rename(_ name: String, session: String, cwd: URL, on connection: ACPConnection) async throws -> Bool
    func promptMeta(deliveryID: String?) -> JSONValue?
    /// 在跑时交出的一句它当场接手：自己停下在跑的那一轮、报那一轮收尾，接着办这一句。别家要先停下、等收尾了再交出（`HostedTurns.send`）
    var takesOver: Bool { get }
    /// 停下在跑的这一轮，回来时都停了；标准的 `session/cancel` 没有回执，发出就回，收尾等那一轮的回应（`HostedTurns`）
    @MainActor func stop(session: String, on connection: ACPConnection) async throws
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

struct ACPBrainSetup {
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
    case turnFinished(failure: String?)
    /// Agent 自己开的那一轮结束了（`cut` 是半路停下或被接手的）；它不这样报 CuePad 开的，那些以回应收尾
    case ownTurnFinished(failure: String?, cut: Bool)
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

    @MainActor func steer(_ text: String, images: [MessageImage], session: String, on connection: ACPConnection) async throws -> ACPSteer? { nil }

    @MainActor func rename(_ name: String, session: String, cwd: URL, on connection: ACPConnection) async throws -> Bool { false }

    func promptMeta(deliveryID: String?) -> JSONValue? { nil }

    var takesOver: Bool { false }

    @MainActor func stop(session: String, on connection: ACPConnection) async throws {
        connection.notify("session/cancel", ["sessionId": .string(session)])
    }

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

    /// 这一轮是半路停下的（`stopReason` 为 `cancelled`）：说到一半的不会再有下文
    static func cut(_ result: JSONValue) -> Bool { result["stopReason"]?.string == "cancelled" }

    static func text(_ content: JSONValue?) -> String {
        if let text = content?["text"]?.string { return text }
        return (content?.array ?? []).compactMap { $0["content"]?["text"]?.string ?? $0["text"]?.string }.joined(separator: "\n")
    }
}
#endif
