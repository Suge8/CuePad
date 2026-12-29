#if os(macOS)
import CueStore
import Foundation

/// Antigravity 一个会话的对话，从 ACP 读出（`ACPRecord`）：不读它的库与会话文件（格式没有承诺）。原料两处来，同一种解法：
/// - `session/load` 的回放：只有你的话（`user_message_chunk`，文字与图各一块，连着的几块是一句）、它说的（`agent_message_chunk`）
///   与工具（`tool_call`，已收成终态），不带时刻、不分轮（1.5.22 实测）：下一句你的话开始就是上一轮做完，回放完最后一轮也算做完；
///   时刻都记成会话列表报的最后活动时刻（`at`）。
/// - CuePad 托管时的实况：Agent 不回显你的话，CuePad 交出的那句（`said`）就是；一轮以 `session/prompt` 的回应结束（`ended`），被停下的记一条“已停止”。
/// 实况与之后的回放要落到库里同样的几条消息：消息的 id 按第几轮编（你的话 `u<轮>`、它的回答 `a<轮>`、停下 `x<轮>`），不按行号。
/// 库里的消息只增不删，所以 Agent 压缩了对话、回放的轮数变少时，后面几轮会盖到原来同号的那几条上。
struct AgyHistory {
    private(set) var checkpoint = HistoryCheckpoint()
    var transcript: History.Transcript
    /// 工具调用的原样那几行（ACP 的 `tool_call`/`tool_call_update`），步骤明细从这里找（`ToolCallDetail.read`）
    private(set) var toolLines = Data()
    private var speech = ""

    init(sessionID: String, cwd: String, files: AttachmentFiles?) {
        checkpoint.sessionID = sessionID
        checkpoint.cwd = cwd
        transcript = History.Transcript(fallbackID: sessionID, files: files)
    }

    var round: Int64 { checkpoint.seq }
    var history: SessionHistory {
        SessionHistory(sessionID: checkpoint.sessionID, cwd: checkpoint.cwd, name: checkpoint.name, firstMessage: checkpoint.firstMessage, lastActivity: checkpoint.lastActivity)
    }

    var whole: SessionTranscript { SessionTranscript(sessionID: checkpoint.sessionID ?? "", messages: transcript.messages, works: transcript.works, recap: checkpoint.projectedRecap) }

    mutating func ingest(_ record: ACPRecord, at: Date) throws {
        checkpoint.lastActivity = at
        switch record {
        case .said(let blocks, let deliveryID):
            try release(at: at)
            var said = transcript.said()
            for block in blocks { try add(block, to: &said) }
            begin(said, deliveryID: deliveryID, at: at)
        case .ended(let stopped):
            try release(at: at)
            finish(stopped: stopped, at: at)
        case .update(let update):
            try updated(update, at: at)
        }
    }

    mutating func named(_ title: String?) { checkpoint.named(title, byYou: false) }

    /// 回放读完：最后一轮也做完了
    mutating func replayed(at: Date) throws {
        try release(at: at)
        if checkpoint.round != nil { finish(stopped: false, at: at) }
    }

    private mutating func updated(_ update: JSONValue, at: Date) throws {
        let kind = update["sessionUpdate"]?.string
        if kind == "user_message_chunk" { return try hold(update["content"], at: at) }
        try release(at: at)
        switch kind {
        case "agent_message_chunk":
            speech += update["content"]?["text"]?.string ?? ""
        case "tool_call":
            spoken(at: at)
            guard let id = update["toolCallId"]?.string else { return }
            let (name, input) = AgyDialect().tool(update)
            let arguments = (try? JSONDecoder().decode(ToolArguments.self, from: input.data)) ?? ToolArguments()
            checkpoint.toolStarted(id: id, name: name, arguments: arguments, at: at)
            try settled(update, at: at)
        case "tool_call_update":
            try settled(update, at: at)
        case "session_info_update":
            named(update["title"]?.string)
        default:
            break
        }
    }

    private mutating func hold(_ content: JSONValue?, at: Date) throws {
        spoken(at: at)
        var said = transcript.said()
        if let held = checkpoint.held { said.restore(text: held.text, stored: held.stored) }
        try add(content ?? [:], to: &said)
        checkpoint.held = HistoryCheckpoint.Held(text: said.text, stored: said.stored, id: "", seq: 0, at: checkpoint.held?.at ?? at)
    }

    private mutating func release(at: Date) throws {
        guard let held = checkpoint.held else { return }
        checkpoint.held = nil
        var said = transcript.said()
        said.restore(text: held.text, stored: held.stored)
        begin(said, deliveryID: nil, at: held.at)
    }

    private mutating func begin(_ said: History.Said, deliveryID: String?, at: Date) {
        spoken(at: at)
        if checkpoint.round != nil { finish(stopped: false, at: at) }
        checkpoint.seq += 1
        checkpoint.said(said, entry("u", 0, at), deliveryID: deliveryID, into: &transcript)
    }

    private mutating func finish(stopped: Bool, at: Date) {
        spoken(at: at)
        if stopped { checkpoint.interrupted(entry("x", 2, at), into: &transcript) } else { checkpoint.answered("", entry("a", 1, at), into: &transcript) }
    }

    /// 一段话到下一个工具或这一轮结束才算说完
    private mutating func spoken(at: Date) {
        guard !speech.isEmpty else { return }
        checkpoint.spoke(speech, entry("a", 1, at), into: &transcript)
        speech = ""
    }

    private func entry(_ kind: String, _ order: Int64, _ at: Date) -> History.Entry {
        History.Entry(id: "\(kind)\(round)", seq: round * 3 + order, at: at)
    }

    private func add(_ block: JSONValue, to said: inout History.Said) throws {
        switch block["type"]?.string {
        case "text": said.text(block["text"]?.string)
        case "image": try said.image(block["data"]?.string.flatMap { Data(base64Encoded: $0) })
        default: break
        }
    }

    private mutating func settled(_ update: JSONValue, at: Date) throws {
        toolLines.append(update.data)
        toolLines.append(0x0A)
        guard let id = update["toolCallId"]?.string, let status = update["status"]?.string, status == "completed" || status == "failed" else { return }
        let images = (update["content"]?.array ?? []).compactMap { $0["content"] }.filter { $0["type"]?.string == "image" }
            .map { $0["data"]?.string.flatMap { Data(base64Encoded: $0) } }
        checkpoint.toolFinished(id: id, failed: status == "failed", images: try transcript.toolImages(images), at: at)
    }
}
#endif
