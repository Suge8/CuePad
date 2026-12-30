#if os(macOS)
import CueStore
import CueText
import Foundation

struct OpenCodeMessage: Decodable, Sendable {
    var id: String
    var type: String
    var text: String?
    var files: [File]?
    var metadata: OpenCodePrompt.Metadata?
    var content: [Content]?
    var finish: String?
    var model: OpenCodeModelRef?
    var status: String?
    var tokens: OpenCodeTokens?
    var error: OpenCodeFailure?
    var outcome: String?
    var time: Time

    struct Time: Decodable, Sendable {
        var created: Double
        var completed: Double?
    }

    struct File: Decodable, Sendable {
        var data: String?
        var mime: String?
    }

    struct Content: Decodable, Sendable {
        var type: String
        var text: String?
        var id: String?
        var name: String?
        var state: ToolState?
        var time: Run?

        struct Run: Decodable, Sendable {
            var ran: Double?
            var completed: Double?

            var start: Date? { ran.map { Date(timeIntervalSince1970: $0 / 1000) } }
            var end: Date? { completed.map { Date(timeIntervalSince1970: $0 / 1000) } }
        }

        private enum Keys: String, CodingKey { case type, text, id, name, state, time }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            type = try c.decode(String.self, forKey: .type)
            text = try c.decodeIfPresent(String.self, forKey: .text)
            id = try c.decodeIfPresent(String.self, forKey: .id)
            name = try c.decodeIfPresent(String.self, forKey: .name)
            state = type == "tool" ? try c.decodeIfPresent(ToolState.self, forKey: .state) : nil
            time = type == "tool" ? try? c.decodeIfPresent(Run.self, forKey: .time) : nil
        }
    }

    struct ToolState: Decodable, Sendable {
        var status: String
        var input: OpenCodeToolInput?
        var error: OpenCodeFailure?
        var images: [Data?] = []

        private struct Block: Decodable {
            var type: String?
            var uri: String?
            var mime: String?
        }

        private enum Keys: String, CodingKey { case status, input, error, content }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            status = try c.decode(String.self, forKey: .status)
            input = try c.decodeIfPresent(OpenCodeToolInput.self, forKey: .input)
            error = try c.decodeIfPresent(OpenCodeFailure.self, forKey: .error)
            let blocks = (try? c.decodeIfPresent([Block].self, forKey: .content)) ?? []
            images = blocks.filter { $0.type == "file" && $0.mime?.hasPrefix("image/") == true }.map { $0.uri.flatMap(ToolImage.data(at:)) }
        }
    }

    var at: Date { Date(timeIntervalSince1970: (time.completed ?? time.created) / 1000) }

    var isComplete: Bool {
        switch type {
        case "assistant": time.completed != nil
        case "compaction": status != "running"
        default: true
        }
    }
}

/// 规则与各家同一处（`HistoryCheckpoint` 的 `said`、`answered`……），这里与 Pi 不同的只有：
/// - CuePad 发的那条在 `metadata.cuepadDelivery` 里带着投送请求 id。
/// - 助手的一步是一条 `assistant`：`finish` 为 `tool-calls` 的只累计工具，其余结束一轮；工具的成败就在同一条里（`state.status`），结果里的图是 `state.content` 里的图片文件块。
/// - `idle` 标记一轮彻底结束（被停止、出错时没有最后的回答）；被停下的那一步带 `aborted` 错误。
/// - 你在终端里直接跑的命令（`shell`）、系统与合成消息、切模型与切 agent 的记录不进对话（终端的对话里它们不是谁说的话）。
enum OpenCodeHistory {
    /// 你拒绝了权限确认时工具的出错原因（2.0.29；那一步随之带着 `aborted` 的错误停下）
    static let declinedTool = "The user declined this tool call"

    struct Checkpoint: Codable, Sendable {
        var cursor: String?
        var position: Int64 = 0
        var history = HistoryCheckpoint()
        var tokens: [TokenDay: TokenCount] = [:]
    }

    private static let pageSize = 100

    @concurrent static func read(
        _ client: OpenCodeClient, _ info: OpenCodeSessionInfo, from checkpoint: Checkpoint?, files: AttachmentFiles
    ) async throws -> (checkpoint: Checkpoint, transcript: SessionTranscript) {
        var next = checkpoint ?? Checkpoint()
        next.history.sessionID = info.id
        next.history.cwd = info.location.directory
        var transcript = History.Transcript(fallbackID: info.id, files: files)
        while true {
            let page = try await self.page(client, session: info.id, from: next.cursor, limit: pageSize)
            if let unfinished = page.data.firstIndex(where: { !$0.isComplete }) {
                for message in page.data[..<unfinished] { try ingest(message, at: &next, &transcript) }
                if unfinished > 0 { next.cursor = try await self.page(client, session: info.id, from: next.cursor, limit: unfinished).cursor?.next }
                break
            }
            for message in page.data { try ingest(message, at: &next, &transcript) }
            if let cursor = page.cursor?.next, !page.data.isEmpty { next.cursor = cursor }
            guard page.data.count == pageSize else { break }
        }
        return (next, SessionTranscript(sessionID: info.id, messages: transcript.messages, works: transcript.works, recap: next.history.projectedRecap))
    }

    @concurrent private static func page(
        _ client: OpenCodeClient, session: String, from cursor: String?, limit: Int
    ) async throws -> OpenCodePage<OpenCodeMessage> {
        let from = cursor.map { "cursor=" + ($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0) } ?? "order=asc"
        return try await client.get(OpenCodePage<OpenCodeMessage>.self, "/api/session/\(session)/message?limit=\(limit)&\(from)")
    }

    private static func ingest(_ message: OpenCodeMessage, at checkpoint: inout Checkpoint, _ transcript: inout History.Transcript) throws {
        try ingest(message, seq: checkpoint.position, &checkpoint.history, &transcript)
        checkpoint.position += 1
        if let tokens = message.tokens { checkpoint.tokens[TokenDay(message.at), default: TokenCount()] += tokens.spent }
    }

    static func ingest(_ message: OpenCodeMessage, seq: Int64, _ cp: inout HistoryCheckpoint, _ transcript: inout History.Transcript) throws {
        cp.seq = seq
        cp.lastActivity = message.at
        let entry = History.Entry(id: message.id, seq: seq, at: message.at)
        switch message.type {
        case "user":
            var said = transcript.said()
            said.text(message.text)
            for file in message.files ?? [] where file.mime?.hasPrefix("image/") == true {
                try said.image(file.data.flatMap { Data(base64Encoded: $0) })
            }
            cp.said(said, entry, deliveryID: message.metadata?.cuepadDelivery, into: &transcript)
        case "assistant":
            if let tokens = message.tokens {
                cp.requested(id: message.id, read: tokens.cache?.read ?? 0, fresh: tokens.input + (tokens.cache?.write ?? 0), lifetime: nil, at: message.at)
            }
            let text = (message.content ?? []).compactMap { $0.type == "text" ? $0.text : nil }.joined(separator: "\n")
            let aborted = message.error?.type == "aborted"
            cp.spoke(text, aborted ? History.Entry(id: message.id + "#said", seq: seq, at: message.at) : entry, into: &transcript)
            for tool in message.content ?? [] where tool.type == "tool" {
                let id = tool.id ?? ""
                cp.toolStarted(id: id, name: tool.name ?? "", arguments: tool.state?.input?.arguments ?? ToolArguments(), at: tool.time?.start ?? message.at)
                if tool.state?.error?.message == Self.declinedTool {
                    cp.toolDeclined(id: id, at: message.at)
                } else if let status = tool.state?.status, status == "completed" || status == "error" {
                    cp.toolFinished(
                        id: id, failed: status == "error", images: try transcript.toolImages(tool.state?.images ?? []), at: tool.time?.end ?? message.at)
                }
            }
            // 被停下的那一步带着 `aborted` 的错误（接着的 `idle` 也是 `interrupted`）
            if aborted { return cp.interrupted(entry, into: &transcript) }
            if message.finish != "tool-calls" { cp.answered("", entry, into: &transcript) }
        case "compaction" where message.status == "completed":
            cp.compacted(entry, into: &transcript)
        case "idle":
            guard cp.round != nil else { return }
            if message.outcome == "interrupted" { cp.interrupted(entry, into: &transcript) } else { cp.answered("", entry, into: &transcript) }
        default: break
        }
    }
}
#endif
