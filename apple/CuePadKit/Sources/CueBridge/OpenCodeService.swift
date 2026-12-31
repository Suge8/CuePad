#if os(macOS)
import CueStore
import Darwin
import Foundation

/// 服务的两种来源：后台服务的登记文件（`AgentPaths.openCodeService`，不在官方文档里）里密码明文，所以只认属于当前用户、只有属主可读写（0600）的普通文件，与 Pi 的 socket 同一条校验；
/// CuePad 自己起的 `opencode serve --stdio`（`OpenCodeClient.serve`）标准输出的第一行是握手（`{"url": …}`），密码是起它时给的。
struct OpenCodeServiceInfo: Equatable, Sendable {
    var url: URL
    var pid: Int32
    var password: String

    static func read(_ file: URL) -> OpenCodeServiceInfo? {
        struct Registration: Decodable { var version: String; var url: URL; var pid: Int32; var password: String }
        var st = stat()
        guard lstat(file.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(), st.st_mode & 0o077 == 0,
              let data = try? Data(contentsOf: file), let registration = try? JSONDecoder().decode(Registration.self, from: data),
              registration.version.hasPrefix("2.") else { return nil }
        return OpenCodeServiceInfo(url: registration.url, pid: registration.pid, password: registration.password)
    }

    static func stdio(_ handshake: Data, pid: Int32, password: String) -> OpenCodeServiceInfo? {
        struct Handshake: Decodable { var url: URL }
        return (try? JSONDecoder().decode(Handshake.self, from: handshake)).map { OpenCodeServiceInfo(url: $0.url, pid: pid, password: password) }
    }

    var startedAt: Date? { SessionProcess.running(pid: pid)?.startDate }
}

struct OpenCodeAPIError: Error, Equatable {
    var status: Int
    var tag: String?
    var message: String
}

/// 一个 OpenCode v2 后台服务的接口（`/api/...`，Basic 认证，用户名固定 `opencode`）。公开文档写的是 v1（`/event`、`properties`），不适用。
/// 跟工作目录有关的接口（模型、命令、待答的权限与表单的全量列表）按请求头 `x-opencode-directory` 取那个目录的。
struct OpenCodeClient: Sendable {
    let service: OpenCodeServiceInfo
    private let session: URLSession
    private let authorization: String

    init(_ service: OpenCodeServiceInfo) {
        self.service = service
        let configuration = URLSessionConfiguration.ephemeral
        // 事件流每 15 秒左右有一行心跳：一分钟收不到任何东西就是服务卡住了，断开重连
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = .infinity
        session = URLSession(configuration: configuration)
        authorization = "Basic " + Data("opencode:\(service.password)".utf8).base64EncodedString()
    }

    private func request(_ method: String, _ path: String, directory: String? = nil, body: (any Encodable)? = nil) throws -> URLRequest {
        var request = URLRequest(url: URL(string: service.url.absoluteString + path)!)
        request.httpMethod = method
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        if let directory {
            request.setValue(directory.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), forHTTPHeaderField: "x-opencode-directory")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        return request
    }

    @discardableResult
    @concurrent func call(_ method: String, _ path: String, directory: String? = nil, body: (any Encodable & Sendable)? = nil) async throws -> Data {
        let (data, response) = try await session.data(for: request(method, path, directory: directory, body: body))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            struct Failure: Decodable { var _tag: String?; var message: String? }
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            throw OpenCodeAPIError(status: status, tag: failure?._tag, message: failure?.message ?? String(decoding: data, as: UTF8.self))
        }
        return data
    }

    @concurrent func get<T: Decodable & Sendable>(_ type: T.Type, _ path: String, directory: String? = nil) async throws -> T {
        try JSONDecoder().decode(T.self, from: await call("GET", path, directory: directory))
    }

    private static let sessionPage = 200

    func sessions(_ filter: String = "") async throws -> [OpenCodeSessionInfo] {
        var all: [OpenCodeSessionInfo] = []
        var cursor: String?
        repeat {
            let query = "limit=\(Self.sessionPage)" + filter + (cursor.map { "&cursor=" + Self.escaped($0) } ?? "")
            let page = try await get(OpenCodePage<OpenCodeSessionInfo>.self, "/api/session?\(query)")
            all += page.data
            cursor = page.data.isEmpty ? nil : page.cursor?.next
        } while cursor != nil
        return all
    }

    /// 这个目录（不给是服务的工作目录）加载完的模型表。服务按目录懒加载：头一回问到一个目录时先答空表，加载完发一声这个目录的 `model.updated`
    /// （2.4.1 实测约 0.3～3 秒；它自己的终端界面也是收到这一声才重取），没有等得了的接口。所以先连上事件流再问，答了空表就等那一声再问：
    /// 那时的才算数，还是空表就是真没有（没连提供方、免费模型关着）。加载早就完了、表又是空的，那一声不会再来：等 `AgentTimeouts.ack` 照空表算。
    func loadedModels(directory: String? = nil, timing: Timing = .system) async throws -> [OpenCodeModel] {
        struct Listed: Decodable, Sendable { var location: OpenCodeLocation; var data: [OpenCodeModel] }
        struct Unloaded: Error {}
        let events = events()
        do {
            return try await withDeadline(AgentTimeouts.ack, timing: timing, orThrow: Unloaded()) {
                var updates = events.makeAsyncIterator()
                let ended = OpenCodeAPIError(status: 0, tag: nil, message: "事件流断了")
                guard try await updates.next()?.type == "server.connected" else { throw ended }
                let listed = try await get(Listed.self, "/api/model", directory: directory)
                guard listed.data.isEmpty else { return listed.data }
                while let event = try await updates.next() {
                    if event.type == "model.updated", event.location == listed.location {
                        return try await get(Listed.self, "/api/model", directory: directory).data
                    }
                }
                throw ended
            }
        } catch is Unloaded {
            return []
        }
    }

    /// 先等模型表加载完（`loadedModels`）再问，之前问到的是空的
    func defaultModel(directory: String? = nil) async throws -> OpenCodeModel? {
        try await get(OpenCodeData<OpenCodeModel?>.self, "/api/model/default", directory: directory).data
    }

    /// 没登录 OpenCode 自己的账号（它的提供方与登录项同名，都是 `opencode`），默认模型又是它家的：这时用的是它对外免费的那几个
    func runsFree(on model: OpenCodeModel?) async throws -> Bool {
        struct Integration: Decodable, Sendable {
            var connections: [Connection]
            struct Connection: Decodable, Sendable {}
        }
        guard let model, model.providerID == "opencode" else { return false }
        return try await get(OpenCodeData<Integration>.self, "/api/integration/\(model.providerID)").data.connections.isEmpty
    }

    static func escaped(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? value }

    /// 连上后第一条是 `server.connected`；服务不续传：断开期间的事件就丢了，重连后要重拉快照。连接断开或出错时流结束（抛错）。
    func events() -> AsyncThrowingStream<OpenCodeEvent, any Error> {
        let (stream, continuation) = AsyncThrowingStream<OpenCodeEvent, any Error>.makeStream()
        let reader = Task { @concurrent in
            do {
                let (bytes, response) = try await session.bytes(for: request("GET", "/api/event"))
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else { throw OpenCodeAPIError(status: status, tag: nil, message: "事件流连不上") }
                let decoder = JSONDecoder()
                for try await line in bytes.lines where line.hasPrefix("data:") {
                    let payload = Data(line.dropFirst(5).utf8)
                    guard let event = try? decoder.decode(OpenCodeEvent.self, from: payload), event.isRelevant else { continue }
                    continuation.yield(event)
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in reader.cancel() }
        return stream
    }
}

struct OpenCodeEvent: Decodable, Sendable {
    var type: String
    /// 服务记下这件事的时刻（毫秒）；`server.connected` 不带，它不是哪个会话的事
    var created: Double?
    var location: OpenCodeLocation?
    var data: Payload

    struct Payload: Decodable, Sendable {
        var sessionID: String?
        var parentID: String?
        var id: String?
        var title: String?
        var agent: String?
        var model: OpenCodeModelRef?
        var name: String?
        var input: OpenCodeToolInput?
        var error: OpenCodeFailure?
        var tokens: OpenCodeTokens?
        var form: OpenCodeForm?
        var action: String?
        var resources: [String]?
        var requestID: String?
        /// 收件箱里的一句（`session.inbox.*`）：`enqueued` 带着它（`item`），之后送进会话（`delivered`）、撤掉（`cancelled`）只带编号
        var inboxID: String?
        var item: Item?
        var content: JSONValue?
        var assistantMessageID: String?
        var ordinal: Int?
        var delta: String?
        var text: String?
        /// 这一步开始的时刻（ms，`session.step.started`），就是这条回答消息的建立时刻
        var started: Double?

        /// `type` 是 `user` 的是一句用户的话（CuePad 交的带 `metadata.cuepadDelivery`，别的客户端说的不带）
        struct Item: Decodable, Sendable { var type: String?; var payload: OpenCodePrompt? }
    }

    var at: Date { created.map { Date(timeIntervalSince1970: $0 / 1000) } ?? .now }

    var isRelevant: Bool {
        if type.hasSuffix(".delta") { return type == "session.text.delta" }
        return type == "server.connected" || type == "model.updated" || type == "command.updated" || type == "mcp.status.changed"
            || type.hasPrefix("session.") || type.hasPrefix("permission.") || type.hasPrefix("form.")
    }
}

struct OpenCodeLocation: Codable, Sendable, Equatable { var directory: String }

struct OpenCodeModelRef: Codable, Sendable, Equatable {
    var id: String
    var providerID: String
    var variant: String?
}

struct OpenCodeFailure: Decodable, Sendable {
    var type: String?
    var message: String?

    var raw: String { ErrorSummary.raw(type: type, message: message ?? type) }
}

struct OpenCodeTokens: Decodable, Sendable {
    var input: Int
    /// 不含思考的那部分（`reasoning`）
    var output: Int?
    var reasoning: Int?
    var cache: Cache?
    struct Cache: Decodable, Sendable { var read: Int; var write: Int }

    /// 这一步请求模型的输入合计（上下文用量的口径，`TurnEvent.context`）：`input` 不含缓存命中与写入，加上它们。
    var prompt: Int { input + (cache?.read ?? 0) + (cache?.write ?? 0) }

    var spent: TokenCount { TokenCount(fresh: input + (cache?.write ?? 0), cached: cache?.read ?? 0, output: (output ?? 0) + (reasoning ?? 0)) }
}

struct OpenCodePrompt: Decodable, Sendable {
    var text: String?
    var metadata: Metadata?
    struct Metadata: Decodable, Sendable { var cuepadDelivery: String? }
}

/// 工具调用的参数：原文（`json`），与摘要（`ToolLog`）认的那几项；OpenCode 的替换写成 `oldString`/`newString`，换成摘要认的写法再解。
struct OpenCodeToolInput: Decodable, Sendable {
    var json: JSONValue
    var arguments: ToolArguments

    private struct Replacement: Decodable {
        var path: String?
        var oldString: String?
        var newString: String?
        func recoded() throws -> Data {
            try JSONSerialization.data(withJSONObject: ["path": path ?? "", "oldText": oldString ?? "", "newText": newString ?? ""])
        }
    }

    init(from decoder: any Decoder) throws {
        json = try JSONValue(from: decoder)
        let replacement = try? Replacement(from: decoder)
        if let replacement, replacement.oldString != nil || replacement.newString != nil {
            arguments = try JSONDecoder().decode(ToolArguments.self, from: replacement.recoded())
        } else {
            arguments = try ToolArguments(from: decoder)
        }
    }
}

/// 待答的表单（`question` 工具就是一张表单）：字段 `q0`、`q1`……
struct OpenCodeForm: Decodable, Sendable {
    var id: String
    var sessionID: String
    var title: String?
    var fields: [Field]

    struct Field: Decodable, Sendable {
        var key: String
        var type: String
        var title: String?
        var description: String?
        var options: [Option]?
        var custom: Bool?
    }

    struct Option: Decodable, Sendable {
        var value: String
        var label: String
        var description: String?
    }
}

struct OpenCodePermission: Decodable, Sendable {
    var id: String
    var sessionID: String
    var action: String
    var resources: [String]
}

struct OpenCodeSessionInfo: Decodable, Sendable {
    var id: String
    var parentID: String?
    var title: String?
    var agent: String?
    var model: OpenCodeModelRef?
    var location: OpenCodeLocation
    var outcome: String?
    var time: Time
    var metadata: Metadata?

    struct Time: Decodable, Sendable {
        var created: Double
        var updated: Double
    }

    struct Metadata: Codable, Sendable { var cuepadBrain: Int32? }

    var updatedAt: Date { Date(timeIntervalSince1970: time.updated / 1000) }
    var createdAt: Date { Date(timeIntervalSince1970: time.created / 1000) }
}

struct OpenCodePage<Item: Decodable & Sendable>: Decodable, Sendable {
    var data: [Item]
    var cursor: Cursor?
    struct Cursor: Decodable, Sendable { var next: String? }
}

struct OpenCodeData<Item: Decodable & Sendable>: Decodable, Sendable {
    var data: Item
}

struct OpenCodeModel: Decodable, Sendable {
    var id: String
    var providerID: String
    var name: String
    var variants: [Variant]?
    var limit: Limit?
    var capabilities: Capabilities?
    var cost: [Cost]?

    struct Variant: Decodable, Sendable { var id: String }
    struct Limit: Decodable, Sendable {
        var context: Int?
        var input: Int?
    }
    struct Capabilities: Decodable, Sendable { var input: [String]? }
    /// 每百万 token 的美元价，按上下文长短分几档，头一档是平常的；没有价的是免费的或自己配的
    struct Cost: Decodable, Sendable {
        var input: Double
        var output: Double
    }

    var price: Double { cost?.first.map { $0.input + $0.output } ?? 0 }

    var key: ModelKey { ModelKey(provider: providerID, id: id) }

    var thinkingLevels: [ThinkingLevel] {
        let levels = (variants ?? []).compactMap { ThinkingLevel(rawValue: $0.id) }
        return levels.isEmpty ? [.off] : levels
    }

    var seesImages: Bool? { capabilities?.input.map { $0.contains("image") } }

    var option: ModelOption {
        ModelOption(key: key, name: name, thinkingLevels: thinkingLevels, acceptsImages: seesImages, price: price)
    }

    func variant(for level: ThinkingLevel) -> String? {
        let level = level.clamped(to: thinkingLevels)
        return level == .off ? nil : level.rawValue
    }

    func ref(_ variant: String?) -> OpenCodeModelRef { OpenCodeModelRef(id: id, providerID: providerID, variant: variant) }
}

struct OpenCodeMCPServer: Decodable, Sendable {
    var name: String
    var status: Status
    struct Status: Decodable, Sendable { var status: String; var error: String? }
}

struct OpenCodeCommand: Decodable, Sendable {
    var name: String
    var description: String?
}

enum OpenCodeAnswer: Encodable {
    case string(String), strings([String]), bool(Bool)
    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .strings(let values): try container.encode(values)
        case .bool(let value): try container.encode(value)
        }
    }
}
#endif
