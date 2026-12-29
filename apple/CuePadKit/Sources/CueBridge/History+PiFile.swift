#if os(macOS)
import CueStore
import CueText
import Foundation

extension History {
    private struct Line: Decodable {
        var type: String
        var id: String?
        var parentId: String?
        var timestamp: String?
        var cwd: String?
        var name: String?
        var message: Message?
        var content: Content?
        var display: Bool?
        var provider: String?
        var modelId: String?
        var thinkingLevel: String?

        var time: Date? { timestamp.flatMap { try? Date($0, strategy: History.timestampStyle) } }
    }

    private struct Message: Decodable {
        var role: String
        var content: Content?
        var stopReason: String?
        var errorMessage: String?
        var cuepadDelivery: String?
        var toolCallId: String?
        var isError: Bool?
        var durationMs: Double?
        var usage: CacheUsage?
        var model: String?
    }

    private enum Content: Decodable {
        case text(String)
        case blocks([Block])

        struct Block: Decodable {
            var type: String
            var text: String?
            /// 图片（type 为 image）：base64 原字节。不解码成 Data：别的块里若有同名字段，整行就解不开了
            var data: String?
            var id: String?
            var name: String?
            var arguments: ToolArguments?
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) { self = .text(s) } else { self = .blocks(try c.decode([Block].self)) }
        }

        var reply: String {
            switch self {
            case .text(let s): s
            case .blocks(let b): b.compactMap { $0.type == "text" ? $0.text : nil }.joined(separator: "\n")
            }
        }

        var images: [Data?] {
            guard case .blocks(let b) = self else { return [] }
            return b.filter { $0.type == "image" }.map { $0.data.flatMap { Data(base64Encoded: $0) } }
        }

        var toolCalls: [Block] {
            guard case .blocks(let b) = self else { return [] }
            return b.filter { $0.type == "toolCall" }
        }

        func said(into said: inout Said) throws {
            switch self {
            case .text(let s): said.text(s)
            case .blocks(let blocks):
                for block in blocks {
                    switch block.type {
                    case "text": said.text(block.text)
                    case "image": try said.image(block.data.flatMap { Data(base64Encoded: $0) })
                    default: break
                    }
                }
            }
        }
    }

    private static let timestampStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// toolResult 行占会话体积的绝大部分（工具输出、图片），摘要只要其中的几样（哪个调用、成没成、何时写下、用了多久）：先按 Pi 现在写出的键序
    /// 在两头取，不做 JSON 解码——行首依次是 type, id, parentId, timestamp, message{role, toolCallId, toolName, …}，
    /// 行尾是 …, isError, durationMs, timestamp。两头没找到想要的（键序变了）就不当快速路径处理，落到完整解码，结果不变、只是慢。
    /// 带图片块的（截屏、读图）也完整解码：图要存进附件（`ToolImage`）；找图片块是一趟 memmem，比解码便宜得多。
    private static let toolResultMarker = Data(#""role":"toolResult""#.utf8)
    private static let toolCallIDMarker = Data(#""toolCallId":""#.utf8)
    private static let failedMarker = Data(#""isError":true"#.utf8)
    private static let succeededMarker = Data(#""isError":false"#.utf8)
    private static let durationMarker = Data(#""durationMs":"#.utf8)
    private static let writtenMarker = Data(#""timestamp":"#.utf8)
    private static let imageMarker = Data(#""type":"image""#.utf8)
    private static let headLength = 512
    private static let tailLength = 128

    static let ingest = SessionFileFormat.lines(decode: { try? decoder.decode(Line.self, from: $0) }, time: \.time, skim: skim, read: read)

    private static func skim(_ raw: UnsafeRawBufferPointer, _ cp: inout HistoryCheckpoint) -> Bool {
        guard let result = toolResult(raw), !contains(raw, imageMarker) else { return false }
        cp.toolFinished(id: result.id, failed: result.failed, at: result.at, took: result.took)
        return true
    }

    private static func read(_ line: Line, at: Date, _ cp: inout HistoryCheckpoint, _ transcript: inout Transcript) throws {
        let entry = Entry(id: line.id ?? "\(cp.seq)", seq: cp.seq, at: at)
        switch line.type {
        case "session":
            cp.sessionID = line.id
            cp.cwd = line.cwd
        case "session_info":
            cp.name = line.name
        case "model_change":
            if let provider = line.provider, let id = line.modelId { cp.model = ModelKey(provider: provider, id: id) }
        case "thinking_level_change":
            cp.thinking = line.thinkingLevel
        case "compaction":
            cp.compacted(entry, into: &transcript)
        case "custom_message":
            // 扩展投进来、在 Pi 里显示的（FireCode 交回子代理结果、审查结论……）；不显示的是只给模型看的上下文，这里也不进
            guard line.display == true, let text = line.content?.reply.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
            cp.machine(text, entry, into: &transcript)
        case "message":
            guard let message = line.message else { return }
            switch message.role {
            case "user":
                var said = transcript.said()
                try message.content?.said(into: &said)
                cp.said(said, entry, deliveryID: message.cuepadDelivery, into: &transcript)
            case "assistant":
                if let usage = message.usage {
                    cp.requested(
                        id: nil, read: usage.read, fresh: usage.fresh, lifetime: usage.lifetime, tiered: message.model?.contains("claude") == true, at: entry.at)
                }
                for call in message.content?.toolCalls ?? [] {
                    cp.toolStarted(id: call.id ?? "", name: call.name ?? "", arguments: call.arguments ?? ToolArguments(), at: entry.at)
                }
                switch message.stopReason {
                case "toolUse": cp.spoke(message.content?.reply ?? "", entry, into: &transcript)
                case "length":
                    cp.answered(message.content?.reply ?? "", entry, into: &transcript)
                    transcript.add(cp, Entry(id: entry.id + "#incomplete", seq: entry.seq, at: entry.at), role: .system, text: ChatNotice.truncated.rawValue)
                case "aborted": cp.interrupted(entry, said: message.content?.reply ?? "", into: &transcript)
                case "error" where message.errorMessage.map(abortMessages.contains) == true:
                    cp.interrupted(entry, said: message.content?.reply ?? "", into: &transcript)
                default: cp.answered(message.content?.reply ?? "", entry, into: &transcript)
                }
            case "toolResult":
                guard let id = message.toolCallId else { return }
                cp.toolFinished(
                    id: id, failed: message.isError == true, images: try transcript.toolImages(message.content?.images ?? []), at: entry.at,
                    took: message.durationMs.map { $0 / 1000 })
            default: break
            }
        default:
            break
        }
    }

    /// 中止信号触发的错误（`AbortError`）的原文：Pi 只在请求自己的中止信号触发时记 `aborted`，工具被停下后接着的那次请求、
    /// 别的信号中止的请求失败时记成 `error`（Pi 1.3 实测：在跑时停下或发来新的一句，常是这样），这一轮其实是被停下的。
    /// 原文按出处核对：Node 的 `AbortError` 与 Pi 的 `abortReason`（"The operation was aborted"）、undici 与 node-fetch
    /// （带句号）、`DOMException` 缺省（"This operation was aborted"）、Pi 各提供方与 OpenAI / Anthropic SDK 的
    /// `APIUserAbortError`（"Request was aborted"，SDK 带句号）、Pi 重试等待被中止（"Request aborted"）。
    private static let abortMessages: Set<String> = [
        "The operation was aborted", "The operation was aborted.", "This operation was aborted",
        "Request was aborted", "Request was aborted.", "Request aborted",
    ]

    private static let decoder = JSONDecoder()

    private static func contains(_ raw: UnsafeRawBufferPointer, _ marker: Data) -> Bool {
        guard let base = raw.baseAddress, !raw.isEmpty else { return false }
        return marker.withUnsafeBytes { memmem(base, raw.count, $0.baseAddress, $0.count) != nil }
    }

    private static func head(_ raw: UnsafeRawBufferPointer) -> UnsafeRawBufferPointer {
        UnsafeRawBufferPointer(rebasing: raw.prefix(headLength))
    }

    private static func isToolResult(_ raw: UnsafeRawBufferPointer) -> Bool {
        contains(head(raw), toolResultMarker)
    }

    private static func toolResult(_ raw: UnsafeRawBufferPointer) -> (id: String, failed: Bool, at: Date, took: TimeInterval?)? {
        let tail = UnsafeRawBufferPointer(rebasing: raw.suffix(tailLength))
        guard isToolResult(raw), contains(tail, failedMarker) || contains(tail, succeededMarker),
              let id = text(after: toolCallIDMarker, in: head(raw)), let written = seconds(after: writtenMarker, in: tail)
        else { return nil }
        return (id, contains(tail, failedMarker), Date(timeIntervalSince1970: written), seconds(after: durationMarker, in: tail))
    }

    private static func seconds(after marker: Data, in raw: UnsafeRawBufferPointer) -> TimeInterval? {
        text(after: marker, in: raw).flatMap(Double.init).map { $0 / 1000 }
    }

    /// `marker` 之后到值结束（引号、逗号或花括号）的那一段
    private static func text(after marker: Data, in raw: UnsafeRawBufferPointer) -> String? {
        guard let base = raw.baseAddress, let hit = marker.withUnsafeBytes({ memmem(base, raw.count, $0.baseAddress, $0.count) }) else { return nil }
        let start = base.distance(to: UnsafeRawPointer(hit)) + marker.count
        return raw[start...].firstIndex { [0x22, 0x2C, 0x7D].contains($0) }.map { String(decoding: raw[start..<$0], as: UTF8.self) }
    }
}
#endif
