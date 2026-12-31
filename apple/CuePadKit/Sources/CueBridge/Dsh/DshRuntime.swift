#if os(macOS)
import CueStore
import Foundation

/// dsh-acp 缺的标准部分由随包插件补上（`dsh-cuepad.mjs` 头注释）。
/// - 会话放哪：用户自己的 DSH_HOME（登录、`acp` profile 里的设置与缺省模型照用），存储根却是 CuePad 在它下面的 `cuepad/sessions`，明文。
///   dsh 的存储是内部格式——按代际迁移、默认每批追加一个 zstd 帧、一个根只认一种编码（混进别的编码它整根拒读），同一根里的明文与压缩
///   不能并存。CuePad 跟读、补写对话要逐行读，所以托管会话进自己的明文根，代价是它们不出现在 dsh 的 web、桌面版的历史里；
///   在 CuePad 的历史里照常接着说。
/// - 不跟读用户在 web、桌面版里的会话：zstd 要另加解压依赖，旧会话还停在 v0–v3 各代的格式（每代各一份解码），读出来也只能看不能控
///   （那些会话的进程不是 CuePad 起的，没有通道）。为只读的历史不值。
/// - 开会话时要的模型在起进程时就给（插件的 `CUEPAD_MODEL`）：dsh-acp 握手时按它判定收不收图，之后换到能看图的模型也一样。
/// - 指引（`SessionBrief`）也在起进程时给（插件的 `CUEPAD_BRIEF`），开的、接着的会话都追加进系统提示。
@MainActor
public final class DshRuntime: AgentRuntime {
    private let bridge: Bridge
    private let host: ACPHost

    public init(
        bridge: Bridge, paths: AgentPaths, brief: SessionBrief, dsh: @escaping @Sendable () async -> URL?,
        locate: @escaping @Sendable () async -> ExecutableLocator = { await .system }, timing: Timing = .system
    ) {
        host = ACPHost(.dsh, bridge: bridge, brief: brief, timing: timing, launching: { model in
            guard let executable = await dsh() else { throw AgentRuntimeError.notInstalled(.dsh) }
            try DshLaunch.prepare(.hosted)
            let environment = await locate().environment(
                launching: executable, overrides: DshLaunch.environment(paths, model: model, brief: brief.text))
            return ACPHost.Launching(executable: executable, environment: environment, dialect: DshDialect(patch: .hosted))
        }, sessionFile: { _, _, opened in opened["_meta"]?["cuepadFile"]?.string.map { URL(filePath: $0) } })
        self.bridge = bridge
    }

    public func start() throws { host.start() }

    public func stop() -> @concurrent @Sendable () async -> Void { host.stop() }

    public func open(
        in directory: URL, launchToken: String, name: String?, model: ModelKey?, thinking: ThinkingLevel?
    ) async throws -> Session.ID {
        // 模型在起进程时给，不再经 `configure` 换：dsh-acp 握手时按开会话的模型判定收不收图
        let id = try await host.open(in: directory, launchToken: launchToken, model: model.map(AgentKind.dsh.modelRef))
        return try await configure(opened: id, name: name, model: nil, thinking: thinking, on: bridge)
    }

    public func released(_ sessionID: String, last: SessionProcess?) async { await host.released(sessionID, last: last) }

    public func resume(_ session: IndexedSession) async throws -> Session.ID { try await host.resume(session) }
}

struct DshDialect: ACPTurnReporter {
    var patch: DshLaunch.Patch = .brain
    static let idle = -32001, dropped = -32002, unsaved = -32003

    var agent: AgentKind { .dsh }
    var arguments: [String] { DshLaunch.arguments(patch) }

    func brain(_ config: CueBrainConfig, directory: URL) throws -> ACPBrainSetup {
        let patch: DshLaunch.Patch = config.mcp.isEmpty ? .bare : .brain
        try DshLaunch.prepare(patch)
        return ACPBrainSetup(arguments: DshLaunch.arguments(patch), environment: try DshLaunch.brainEnvironment(in: directory, prompt: config.systemPrompt, model: config.model), meta: nil)
    }

    @MainActor func steer(
        _ text: String, images: [MessageImage], deliveryID: String?, session: String, on connection: ACPConnection
    ) async throws -> ACPSteer? {
        let images: [JSONValue] = images.map { ["mimeType": .string($0.mimeType), "data": .string($0.data.base64EncodedString())] }
        var params: [String: JSONValue] = ["sessionId": .string(session), "text": .string(text), "images": .array(images)]
        params["delivery"] = deliveryID.map(JSONValue.string)
        do {
            let steered = try await connection.call("_cuepad/steer", .object(params))
            return ACPSteer(claim: steered["messageId"]?.string)
        } catch ACPError.server(Self.idle, _) {
            return nil
        }
    }

    func signals(_ method: String, _ params: JSONValue) -> [ACPSignal] {
        switch method {
        case "_cuepad/claimed": params["messageId"]?.string.map { [.claimed($0)] } ?? []
        case "_cuepad/turn" where params["running"]?.bool == true: [.began(Self.opener(params["by"]), asks: params["asks"]?.bool == true)]
        case "_cuepad/turn": [.rested(failure: params["error"]?.string, cut: params["stopReason"]?.string == "cancelled")]
        default: []
        }
    }

    @MainActor func rename(_ name: String, session: String, cwd: URL, on connection: ACPConnection) async throws -> Bool {
        try await connection.call("_cuepad/rename", ["sessionId": .string(session), "name": .string(name)])
        return true
    }

    private static func opener(_ by: JSONValue?) -> TurnOpener? {
        guard let delivery = by?["delivery"]?.string.flatMap(UUID.init(uuidString:)), let cue = by?["cue"]?.bool else { return nil }
        return TurnOpener(delivery: delivery, cue: cue)
    }

    @MainActor func say(
        _ blocks: [JSONValue], deliveryID: String?, by opener: TurnOpener?, session: String, on connection: ACPConnection, answered: @escaping @MainActor () -> Void
    ) async throws {
        var params: [String: JSONValue] = ["sessionId": .string(session), "prompt": .array(blocks)]
        params["delivery"] = deliveryID.map(JSONValue.string)
        params["by"] = opener.map { ["delivery": .string($0.delivery.uuidString), "cue": .bool($0.cue)] }
        do {
            try await connection.call("_cuepad/say", .object(params), answered: answered)
        } catch ACPError.server(Self.dropped, _) {
            throw BridgeError.rejected(.stopped)
        } catch ACPError.server(Self.unsaved, let reason) {
            throw BridgeError.operationStarted(.verbatim(reason))
        } catch ACPError.server(_, let reason) {
            throw BridgeError.refused(reason)
        }
    }

    @MainActor func stop(session: String, on connection: ACPConnection) async throws {
        try await connection.call("_cuepad/stop", ["sessionId": .string(session)])
    }
}
#endif
