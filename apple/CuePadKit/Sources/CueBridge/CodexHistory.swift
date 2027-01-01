#if os(macOS)
import CueStore
import CueText
import Foundation

/// `final_answer` 是最后一段，结束这一轮：Codex 先报歇下、钩子返回后才写 `task_complete`，等它的话歇下时对话里还没有回答；没有回答就结束的轮由 `task_complete` 结束。
/// `ImageView` 的条目只带路径（view_image 看的那个本机文件），读的时候从文件取。`response_item` 里同一条你的话没有 `client_id`，不读；
/// 只读 CuePad 直接写进会话的那几句（`CodexDriver.mention`）：它们只有这一行，凭编号认（`itemPrefix`）。
enum CodexHistory {
    /// CuePad 发出的话写进 `clientUserMessageId` 的前缀，后接投送请求的 UUID：终端里打的话 Codex 也给一个随机 UUID，靠前缀分开。
    static let clientIDPrefix = "cuepad-"

    static func clientID(for deliveryID: String?) -> String {
        deliveryID.map { clientIDPrefix + $0 } ?? UUID().uuidString
    }

    private static let itemPrefix = "msg_" + clientIDPrefix

    static func itemID(for deliveryID: String?) -> String { "msg_" + clientID(for: deliveryID) }

    /// 交出时给的标识是哪一句：会话的带前缀，大脑的不带
    static func sent(_ clientID: String) -> UUID? {
        UUID(uuidString: clientID.hasPrefix(clientIDPrefix) ? String(clientID.dropFirst(clientIDPrefix.count)) : clientID)
    }

    /// 全部会话共用一个：Codex 改名（`/rename`、`thread/name/set`）与终端界面自动起名都追加一行 `{id, thread_name}`，同一会话最后一行为准。
    static let sidecar = SessionFileFormat.Sidecar(file: { file in
        var home = file
        for _ in 0..<5 { home.deleteLastPathComponent() }
        return home.appending(path: indexFile)
    }, name: name)

    private static func name(in data: Data, sessionID: String) -> String? {
        let id = Data(sessionID.utf8)
        return data.split(separator: 0x0A).last { $0.firstRange(of: id) != nil }
            .flatMap { try? decoder.decode(IndexEntry.self, from: Data($0)) }.flatMap { $0.id == sessionID ? $0.threadName : nil }
    }

    private static let indexFile = "session_index.jsonl"

    private struct IndexEntry: Decodable {
        var id: String
        var threadName: String?

        private enum CodingKeys: String, CodingKey {
            case id
            case threadName = "thread_name"
        }
    }

    static let ingest = SessionFileFormat.lines(
        decode: { try? decoder.decode(Line.self, from: $0) }, time: { $0.timestamp.flatMap { try? Date($0, strategy: timestampStyle) } }, read: read)

    private static func read(_ line: Line, at: Date, _ cp: inout HistoryCheckpoint, _ transcript: inout History.Transcript) throws {
        switch (line.type, line.payload.type) {
        case ("session_meta", _):
            cp.sessionID = line.payload.id
            cp.cwd = line.payload.cwd
            // 子代理自己的会话文件与主会话同层，它的过程在主会话的子代理里看
            if line.payload.parentThreadID != nil { cp.excluded = true }
        case ("turn_context", _):
            if let model = line.payload.model { cp.model = ModelKey(provider: CodexModel.provider, id: model) }
            if let effort = line.payload.effort { cp.thinking = CodexModel.thinking(effort).rawValue }
        case ("response_item", "message"):
            guard let id = line.payload.id, id.hasPrefix(itemPrefix) else { return }
            var said = transcript.said()
            for part in line.payload.content?.parts ?? [] {
                if let url = part.imageURL { try said.image(ToolImage.data(at: url)) } else { said.text(part.text) }
            }
            cp.said(said, History.Entry(id: id, seq: cp.seq, at: at), deliveryID: String(id.dropFirst(itemPrefix.count)), into: &transcript)
        case ("event_msg", "task_started"):
            cp.roundStarted(at: at, into: &transcript)
        case ("event_msg", "turn_aborted"):
            cp.interrupted(History.Entry(id: "aborted-\(cp.seq)", seq: cp.seq, at: at), into: &transcript)
        case ("event_msg", "task_complete"):
            cp.answered("", History.Entry(id: "complete-\(cp.seq)", seq: cp.seq, at: at), into: &transcript)
        case ("event_msg", "token_count"):
            // 每次模型请求写完它的各项之后一行。只有回答、没调工具的一轮，这一行落在回答之后，那一轮已经结束：照常记进缓存的前后，那一轮上不显示。
            // 输入里含缓存命中的。Codex 不报保留时长，按 30 分钟估：OpenAI 的文档写延长保留「通常约 30 分钟、最长 24 小时」，
            // 内存里的那档「5–10 分钟、最长 1 小时」；本机 12 个会话里隔 10–60 分钟的 9 次有 7 次还接得上
            if let usage = line.payload.info?.last {
                cp.requested(id: nil, read: usage.cached, fresh: usage.input - usage.cached, lifetime: nil, guess: 1_800, at: at)
            }
        case ("event_msg", "item_completed"):
            guard let item = line.payload.item else { return }
            let started = line.payload.startedAt.map { Date(timeIntervalSince1970: $0 / 1000) }
            try completed(item, started: started ?? at, History.Entry(id: item.id ?? "\(cp.seq)", seq: cp.seq, at: at), into: &cp, transcript: &transcript)
        default:
            break
        }
    }

    private static func completed(
        _ item: Item, started: Date, _ entry: History.Entry, into cp: inout HistoryCheckpoint, transcript: inout History.Transcript
    ) throws {
        switch item.type {
        case "UserMessage":
            var said = transcript.said()
            var skill = item.content?.first { $0.type == "skill" }?.name.map { "/skill:\($0)" }
            for input in item.content ?? [] {
                switch input.type {
                case "text":
                    said.text([skill, input.text].compactMap(\.self).joined(separator: " "))
                    skill = nil
                case "image": try said.image(input.imageURL.flatMap(ToolImage.data(at:)))
                default: break
                }
            }
            if let skill { said.text(skill) }
            let delivery = item.clientID.flatMap { $0.hasPrefix(clientIDPrefix) ? String($0.dropFirst(clientIDPrefix.count)) : nil }
            cp.said(said, entry, deliveryID: delivery, into: &transcript)
        case "AgentMessage":
            let text = (item.content ?? []).compactMap(\.text).joined(separator: "\n")
            if item.phase == "final_answer" { cp.answered(text, entry, into: &transcript) } else { cp.spoke(text, entry, into: &transcript) }
        case "ContextCompaction":
            cp.compacted(entry, into: &transcript)
        default:
            guard cp.round != nil else { return }
            for call in toolCalls(item) {
                cp.toolStarted(id: call.id, name: call.name, arguments: call.arguments, at: started)
                if item.status == "declined" {
                    cp.toolDeclined(id: call.id, at: entry.at)
                } else {
                    cp.toolFinished(id: call.id, failed: call.failed, images: try transcript.toolImages(call.images), at: entry.at)
                }
            }
        }
    }

    private static let changeSeparator = " "

    static func changeCall(_ call: String) -> (item: String, path: String?) {
        guard let cut = call.firstRange(of: changeSeparator) else { return (call, nil) }
        return (String(call[..<cut.lowerBound]), String(call[cut.upperBound...]))
    }

    private struct ToolCall {
        var id: String
        var name: String
        var arguments: ToolArguments
        var failed: Bool
        var images: [Data?] = []
    }

    private static func toolCalls(_ item: Item) -> [ToolCall] {
        let id = item.id ?? UUID().uuidString
        switch item.type {
        case "CommandExecution":
            var arguments = ToolArguments()
            arguments.command = item.command?.last
            return [ToolCall(id: id, name: "bash", arguments: arguments, failed: item.status != "completed" || (item.exitCode ?? 0) != 0)]
        case "FileChange":
            let failed = item.status.map { $0 != "completed" } ?? false
            return (item.changes ?? [:]).sorted { $0.key < $1.key }.map { path, change in
                ToolCall(id: id + changeSeparator + path, name: "edit", arguments: change.arguments(path: path), failed: failed)
            }
        case "McpToolCall":
            return [ToolCall(
                id: id, name: item.tool ?? "mcp", arguments: ToolArguments(), failed: item.status.map { $0 != "completed" } ?? false,
                images: item.result?.images ?? [])]
        case "ImageView":
            var arguments = ToolArguments()
            arguments.path = item.path.flatMap { URL(string: $0)?.path }
            return [ToolCall(id: id, name: "read", arguments: arguments, failed: false, images: [item.path.flatMap(ToolImage.data(at:))])]
        case "WebSearch":
            var arguments = ToolArguments()
            arguments.pattern = item.query
            return [ToolCall(id: id, name: "grep", arguments: arguments, failed: false)]
        default:
            return []
        }
    }

    struct LastTurn {
        var plan: Bool
        var interrupted: Bool
    }

    @concurrent static func lastTurn(in file: URL) async -> LastTurn? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let block: UInt64 = 64 * 1024
        guard var end = try? handle.seekToEnd() else { return nil }
        var head = Data()
        var interrupted: Bool?
        while end > 0 {
            let start = end > block ? end - block : 0
            guard (try? handle.seek(toOffset: start)) != nil, let chunk = try? handle.read(upToCount: Int(end - start)) else { return nil }
            var lines = (chunk + head).split(separator: 0x0A)
            head = start > 0 && !lines.isEmpty ? Data(lines.removeFirst()) : Data()
            for line in lines.reversed() {
                guard line.firstRange(of: Data("task_".utf8)) != nil || line.firstRange(of: Data("turn_aborted".utf8)) != nil,
                      let event = try? decoder.decode(Lifecycle.self, from: Data(line)), event.type == "event_msg" else { continue }
                switch event.payload.type {
                case "task_started": return LastTurn(plan: event.payload.mode == "plan", interrupted: interrupted ?? false)
                case "task_complete": interrupted = interrupted ?? false
                case "turn_aborted": interrupted = interrupted ?? (event.payload.reason == "interrupted")
                default: break
                }
            }
            end = start
        }
        return nil
    }

    private struct Lifecycle: Decodable {
        var type: String
        var payload: Payload

        struct Payload: Decodable {
            var type: String?
            var reason: String?
            var mode: String?

            private enum CodingKeys: String, CodingKey {
                case type, reason
                case mode = "collaboration_mode_kind"
            }
        }
    }

    private static let timestampStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let decoder = JSONDecoder()

    private struct Line: Decodable {
        var timestamp: String?
        var type: String
        var payload: Payload
    }

    private struct Payload: Decodable {
        var type: String?
        var id: String?
        var cwd: String?
        var parentThreadID: String?
        var item: Item?
        var content: Parts?
        var startedAt: Double?
        var info: TokenInfo?
        var model: String?
        var effort: String?

        private enum CodingKeys: String, CodingKey {
            case type, id, cwd, item, content, info, model, effort
            case parentThreadID = "parent_thread_id"
            case startedAt = "started_at_ms"
        }
    }

    /// 形状不认得时当没有，不连累整行。
    private struct Parts: Decodable {
        var parts: [Content]

        init(from decoder: any Decoder) throws { parts = (try? decoder.singleValueContainer().decode([Content].self)) ?? [] }
    }

    /// 限额更新时也写一行 `token_count`，那时 `info` 为空。形状不认得时当没有，不连累整行。
    private struct TokenInfo: Decodable {
        var last: Usage?

        struct Usage: Decodable {
            var input: Int
            var cached: Int

            private enum CodingKeys: String, CodingKey {
                case input = "input_tokens"
                case cached = "cached_input_tokens"
            }
        }

        private enum CodingKeys: String, CodingKey { case last = "last_token_usage" }

        init(from decoder: any Decoder) throws {
            last = try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Usage.self, forKey: .last)
        }
    }

    private struct Item: Decodable {
        var type: String
        var id: String?
        var clientID: String?
        var content: [Content]?
        var command: [String]?
        var status: String?
        var exitCode: Int?
        var changes: [String: Change]?
        var tool: String?
        var query: String?
        var phase: String?
        var path: String?
        var result: ToolResult?

        private enum CodingKeys: String, CodingKey {
            case type, id, content, command, status, changes, tool, query, phase, path, result
            case clientID = "client_id"
            case exitCode = "exit_code"
        }
    }

    private struct Content: Decodable {
        var type: String
        var text: String?
        var imageURL: String?
        var name: String?

        private enum CodingKeys: String, CodingKey {
            case type, text, name
            case imageURL = "image_url"
        }
    }

    private struct ToolResult: Decodable {
        var images: [Data?] = []

        private struct Block: Decodable {
            var type: String?
            var data: String?
        }

        private enum CodingKeys: String, CodingKey { case content }

        init(from decoder: any Decoder) throws {
            let blocks = (try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent([Block].self, forKey: .content)) ?? []
            images = blocks.filter { $0.type == "image" }.map { $0.data.flatMap { Data(base64Encoded: $0) } }
        }
    }

    private struct Change: Decodable {
        var type: String?
        var content: String?
        var unifiedDiff: String?

        private enum CodingKeys: String, CodingKey {
            case type, content
            case unifiedDiff = "unified_diff"
        }

        func arguments(path: String) -> ToolArguments {
            var object: [String: String] = ["path": path]
            switch type {
            case "add":
                object["content"] = content ?? ""
            case "delete":
                (object["oldText"], object["newText"]) = (content ?? "", "")
            default:
                let lines = (unifiedDiff ?? "").split(separator: "\n", omittingEmptySubsequences: false)
                    .filter { !$0.hasPrefix("+++") && !$0.hasPrefix("---") }
                object["oldText"] = lines.filter { $0.hasPrefix("-") }.map { $0.dropFirst() }.joined(separator: "\n")
                object["newText"] = lines.filter { $0.hasPrefix("+") }.map { $0.dropFirst() }.joined(separator: "\n")
            }
            return (try? JSONEncoder().encode(object)).flatMap { try? JSONDecoder().decode(ToolArguments.self, from: $0) } ?? ToolArguments()
        }
    }
}
#endif
