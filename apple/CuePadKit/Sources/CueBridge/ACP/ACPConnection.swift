#if os(macOS)
import CueStore
import Foundation

/// Agent Client Protocol v1（https://agentclientprotocol.com/protocol/overview ）：JSON-RPC 2.0。客户端能力一项不报：文件与终端都由 Agent 自己做。
/// 回应在读到它的那一行当场交出（`request` 的 `reply`、`call` 的 `read`），与前后的通知同一先后；一轮（`session/prompt`）结束它才回，不限时。
/// Agent 发来的请求交给 `onRequest`，它不接（返回 false）的回“没有这个方法”，不让对方干等。
@MainActor
final class ACPConnection {
    let process: ChildProcess
    private(set) var agent: JSONValue = [:]
    var onNotification: ((String, JSONValue) -> Void)?
    var onRequest: ((String, JSONValue, JSONValue) -> Bool)?
    var onClose: (() -> Void)?
    private var nextID = 0
    private let replies = PendingReplies<UUID, JSONValue>(timeout: AgentTimeouts.reply, timeoutError: ACPError.timedOut)
    private var inOrder: [Int: (Result<JSONValue, ACPError>) -> Void] = [:]
    private var reader: Task<Void, Never>?

    private init(_ process: ChildProcess) {
        self.process = process
        reader = Task { [weak self] in
            for await line in process.output { self?.receive(line) }
            self?.closed()
        }
    }

    static func launch(
        _ executable: URL, _ arguments: [String], environment: [String: String], directory: URL? = nil, timing: Timing = .system,
        spawned: (ChildProcess) async throws -> Void = { _ in }
    ) async throws -> ACPConnection {
        let process = try await ChildProcess(
            executable, arguments, directory: directory, environment: environment, placement: .group, input: .pipe, output: .lines, timing: timing)
        let connection = ACPConnection(process)
        do {
            try await spawned(process)
            connection.agent = try await connection.call("initialize", [
                "protocolVersion": 1, "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
                "clientInfo": ["name": "cuepad", "title": "CuePad", "version": "1"],
            ])
        } catch {
            await connection.shutdown()
            throw error
        }
        return connection
    }

    /// 只握手、发 `authenticate`（`AgentLogin.acp`），交出的是它的进程：登完回了就关标准输入请它退出（退出码 0），回错误或没回就退出了的结束它（不是 0）。
    /// 登录不限时，用不限时的 `request`。
    static func authenticate(_ executable: URL, _ arguments: [String], environment: [String: String], method: String) async throws -> ChildProcess {
        let connection = try await launch(executable, arguments, environment: environment)
        connection.request("authenticate", ["methodId": .string(method)]) { reply in
            if case .success = reply { connection.process.closeInput() } else { connection.process.end() }
        }
        return connection.process
    }

    var isClosed: Bool { replies.isClosed }

    /// 等到回应才返回，那时紧跟着回应的通知已经处理过了：得赶在它们之前做的放进 `read`。
    /// `answered`：对方回话了或连接断了时调，这边早已不等了（超时、被取消）也照调。
    @discardableResult
    func call(
        _ method: String, _ params: JSONValue, read: @escaping @MainActor (JSONValue) -> Void = { _ in }, answered: @escaping @MainActor () -> Void = {}
    ) async throws -> JSONValue {
        let call = UUID()
        return try await replies.request(call) {
            request(method, params) { [weak self] reply in
                answered()
                guard let self, replies.awaits(call) else { return }
                if case .success(let result) = reply { read(result) }
                replies.resolve(call, with: reply.mapError { $0 })
            }
        }
    }

    func request(_ method: String, _ params: JSONValue, reply: @escaping (Result<JSONValue, ACPError>) -> Void) {
        guard !isClosed else { return reply(.failure(.closed)) }
        nextID += 1
        inOrder[nextID] = reply
        send(["jsonrpc": "2.0", "id": .number(Double(nextID)), "method": .string(method), "params": params])
    }

    func notify(_ method: String, _ params: JSONValue) {
        send(["jsonrpc": "2.0", "method": .string(method), "params": params])
    }

    func respond(to id: JSONValue, result: JSONValue) {
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    func shutdown() async {
        await process.stop()
        await reader?.value
    }

    /// 回应里的错误：原话是 `data` 里的具体原因（字符串，或带 `message` 的对象），没有就是 `message`。
    private static func error(in message: JSONValue) -> ACPError? {
        guard let error = message["error"] else { return nil }
        let text = error["data"]?.string ?? error["data"]?["message"]?.string ?? error["message"]?.string ?? ""
        return .server(code: error["code"]?.int ?? 0, message: text)
    }

    private func send(_ message: JSONValue) {
        guard !isClosed else { return }
        process.write(message.data)
    }

    private func receive(_ data: Data) {
        guard let message = JSONValue.parse(data) else { return }
        if let method = message["method"]?.string {
            let params = message["params"] ?? [:]
            guard let id = message["id"] else {
                onNotification?(method, params)
                return
            }
            if onRequest?(method, params, id) != true {
                send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": .string("CuePad 不处理 \(method)")]])
            }
        } else if let id = message["id"]?.int, let reply = inOrder.removeValue(forKey: id) {
            reply(Self.error(in: message).map { .failure($0) } ?? .success(message["result"] ?? [:]))
        }
    }

    private func closed() {
        guard !isClosed else { return }
        replies.closeAll(ACPError.closed)
        let waiting = inOrder.values
        inOrder = [:]
        for reply in waiting { reply(.failure(.closed)) }
        onClose?()
    }
}

enum ACPError: Error {
    case server(code: Int, message: String)
    case closed
    case timedOut

    /// ACP 里换到不存在的模型、强度时回它。
    static let invalidParams = -32602
    /// 要先登录（ACP 的 `auth_required`）
    static let authRequired = -32000
}

extension ACPError: ShownError {
    var shown: String.LocalizationValue {
        switch self {
        case .server(_, let message): "Agent 拒绝了：\(message)"
        case .closed: "Agent 没有回应就退出了"
        case .timedOut: "Agent 没有及时回应"
        }
    }
}
#endif
