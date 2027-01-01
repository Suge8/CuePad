#if os(macOS)
import CueStore
import CueText
import Foundation

public struct HistoryCheckpoint: Sendable, Codable, Equatable {
    var rules = ReadRules()
    public internal(set) var offset: UInt64 = 0
    public internal(set) var modified: Date?
    var sidecarModified: Date?
    var fingerprint: UInt64 = 0
    var fingerprintLength = 0
    var sessionID: String?
    var cwd: String?
    var name: String?
    var nameIsYours = false
    var lastActivity: Date?
    var firstMessage: String?
    var model: ModelKey?
    var thinking: String?
    var seq: Int64 = 0
    var round: Round?
    var reply: Reply?
    var recap = Recap()
    var deliveries: [String: String] = [:]
    /// 解码时认出这个文件不是会话列表里的会话（如 Codex 子代理自己的会话文件，与主会话同层）：索引器不发出它
    var excluded = false
    /// 你说的一句、还在等它的投送请求 id：Grok 把发它的请求 id 写在它之后的那几行上（`GrokHistory`），等到下一行再照常 `said`
    var held: Held?
    /// dsh 的收件箱（`DshHistory`）
    var inbox: Inbox?
    /// 他按下的 `/goal …`，目标还没开始做（`DshHistory`）
    var goal: String?
    var cache = CacheTrack()
    /// 读到现在有几行读不懂（`History.Transcript.unreadable`）：索引器据此在诊断里记一笔
    public internal(set) var unreadable = 0

    struct CacheTrack: Sendable, Codable, Equatable {
        var lastRead: Int?
        var lastAt: Date?
        var lifetime: TimeInterval?
        var rebuilt = false
        /// 已经记过的那条助手消息：Claude Code 把一条消息按内容块拆成几行写，每行带同一份用量
        var counted: String?
    }

    struct ReadRules: Codable, Equatable {
        static let current = 11
        let version: Int

        init() { version = Self.current }

        init(from decoder: any Decoder) throws {
            version = try decoder.singleValueContainer().decode(Int.self)
            guard version == Self.current else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "读的规则换了版本"))
            }
        }

        func encode(to encoder: any Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(version)
        }
    }

    func isCurrent(size: UInt64, modified: Date, sidecarModified: Date?) -> Bool {
        offset == size && self.modified == modified && self.sidecarModified == sidecarModified
    }

    struct Round: Sendable, Codable, Equatable {
        var startedAt: Date?
        var tools = ToolLog()
        var declined = false
        /// 这一轮说完了的那条助手消息的 id（Claude Code：`stop_reason` 不是 `tool_use`，没有文字）：紧接着它写的 `turn_duration` 才收这一轮（`ClaudeHistory`）
        var endedBy: String?
        /// 开了头、还没迈步（dsh 上下文快满时先压缩）：什么都还没读、没做
        var idle: Bool?
    }

    struct Inbox: Sendable, Codable, Equatable {
        /// 各队列里排着的，按位置：你的话；别的来源的只占个位子
        var queues: [String: [Held?]] = [:]
        /// 它取走时已经算进对话、还没等到那条 `user/message` 的（消息 id）
        var taken: Set<String> = []
    }

    struct Held: Sendable, Codable, Equatable {
        var text: String
        var stored: String
        var id: String
        var seq: Int64
        var at: Date
        var delivery: String?
    }

    struct Reply: Sendable, Codable, Equatable {
        var text: String
        var id: String
        var seq: Int64
        var at: Date
    }
}

extension HistoryCheckpoint {
    var lastTurnStart: Date? {
        if let round { return round.startedAt }
        return recap.answeredAt
    }

    var projectedRecap: Recap {
        var projected = recap
        projected.pendingTools = round?.tools.soFar
        projected.pendingTools?.since = round?.startedAt
        return projected
    }

    mutating func named(_ title: String?, byYou: Bool) {
        guard let title, !title.isEmpty, byYou || !nameIsYours else { return }
        name = title
        nameIsYours = byYou
    }

    mutating func said(_ said: History.Said, _ entry: History.Entry, deliveryID: String?, into transcript: inout History.Transcript) {
        guard !said.isNote else { return }
        if firstMessage == nil { firstMessage = SessionName.firstMessage(said.text) }
        guard MessageEnvelope.parse(said.text) == nil else { return machine(said.text, entry, deliveryID: deliveryID, into: &transcript) }
        round?.tools.stopWaiting()
        if reply != nil {
            settleReply(into: &transcript)
            round = Round(startedAt: entry.at)
        }
        if round?.startedAt == nil { round = Round(startedAt: entry.at, tools: round?.tools ?? ToolLog()) }
        transcript.add(self, entry, role: .user, text: said.stored, deliveryID: deliveryID)
        recap.pendingPrompt = History.clip(History.collapsed(SkillCall.shown(said.text)), Recap.promptLimit)
    }

    mutating func machine(_ text: String, _ entry: History.Entry, deliveryID: String? = nil, into transcript: inout History.Transcript) {
        round?.tools.stopWaiting()
        // 说过话的一轮，从何时起不再改：说完了的各拍已经照那时的记下
        if round?.startedAt == nil, reply == nil { round = Round(startedAt: entry.at, tools: round?.tools ?? ToolLog()) }
        transcript.add(self, entry, role: .machine, text: text, deliveryID: deliveryID)
    }

    /// 前一轮没收尾就断了的，说过的先落成它自己的回答
    mutating func roundStarted(at date: Date, into transcript: inout History.Transcript) {
        settleReply(into: &transcript)
        round = Round(startedAt: date)
    }

    mutating func toolStarted(id: String, name: String, arguments: ToolArguments, at start: Date) {
        var current = round ?? Round(startedAt: nil)
        current.tools.start(id: id, name: name, arguments: arguments, cwd: cwd, at: start)
        round = current
    }

    mutating func toolFinished(id: String, failed: Bool, images: [String] = [], at end: Date, took: TimeInterval? = nil) {
        round?.tools.finish(id: id, failed: failed, images: images, at: end, took: took)
    }

    /// 一次模型请求的用量（`read` 从缓存读的，`fresh` 原价送的：没缓存的输入加写进缓存的）。`id` 相同的只记一次。
    /// `lifetime` 是 Agent 报的保留时长；没报而 `tiered`（Anthropic 的模型，只有 5 分钟与 1 小时两档）时从这个会话见过的推：
    /// 隔了 5 分钟以上还接得上，就是 1 小时那一档（Pi 的会话文件不写档位）。
    /// 都没有时按 `guess` 估，记成估的：缺省一小时（过了一小时哪家的缓存都多半不在了，不会乱报），知道得更细的给自己的。
    /// 没接上缓存的判定照 whycodes：上一次读过至少 `cacheFloor`、这一次读的不到它的四分之一、原价送的至少 `cacheFloor`；
    /// 比 Claude Code 用量页的口径（少读 5% 且 2000 以上）保守，正常往后追加的不会误报。刚压缩完的那一次是预料中的重建。
    mutating func requested(id: String?, read: Int, fresh: Int, lifetime: TimeInterval?, tiered: Bool = false, guess: TimeInterval = 3_600, at: Date) {
        guard read + fresh > 0, id == nil || id != cache.counted else { return }
        let before = cache.lastRead ?? 0
        let missed = !cache.rebuilt && before >= Self.cacheFloor && read < before / 4 && fresh >= Self.cacheFloor
        let outlivedShort = cache.lastAt.map { at.timeIntervalSince($0) > 360 } == true && before >= Self.cacheFloor && read >= before * 3 / 4
        if let lifetime { cache.lifetime = lifetime } else if tiered, outlivedShort { cache.lifetime = 3_600 }
        cache.counted = id
        cache.lastRead = read
        cache.lastAt = at
        cache.rebuilt = false
        round?.tools.requested(context: read + fresh, recached: missed ? fresh : 0, warmUntil: at + (cache.lifetime ?? guess), estimated: cache.lifetime == nil)
    }

    static let cacheFloor = 2_048

    mutating func toolDeclined(id: String, at end: Date) {
        toolFinished(id: id, failed: true, at: end, took: 0)
        round?.declined = true
    }

    mutating func spoke(_ text: String, _ entry: History.Entry, into transcript: inout History.Transcript) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        var current = round ?? Round(startedAt: nil)
        let over = current.tools.say(transcript.spoke(self, entry, text: text))
        round = current
        // 编号只看是哪一轮、排第几：重读一遍切在同样的地方，还是同样几条
        if let over {
            let beat = History.Entry(id: "beat/\(current.startedAt?.stored ?? 0)/\(over.earlier ?? 0)", seq: entry.seq, at: entry.at)
            transcript.add(self, beat, role: .beat, text: "", tools: over, roundStartedAt: current.startedAt)
        }
        reply = Reply(text: text, id: entry.id, seq: entry.seq, at: entry.at)
    }

    mutating func answered(_ text: String, _ entry: History.Entry, into transcript: inout History.Transcript) {
        spoke(text, entry, into: &transcript)
        if reply == nil, let prompt = recap.pendingPrompt { recap = Recap(lastPrompt: prompt, lastReply: "") }
        endRound(at: entry.at, into: &transcript)
    }

    mutating func interrupted(_ entry: History.Entry, said: String = "", into transcript: inout History.Transcript) {
        guard let current = round else { return }
        spoke(said, History.Entry(id: entry.id + "#said", seq: entry.seq, at: entry.at), into: &transcript)
        // 一句没说就停下的，回答记成空的：留着上一轮的，外层会把那句当成这一轮的
        if reply == nil { recap = Recap(lastPrompt: recap.pendingPrompt ?? recap.lastPrompt, lastReply: "") }
        endRound(at: entry.at, into: &transcript)
        transcript.add(self, entry, role: .system, text: (current.declined ? ChatNotice.declined : .stopped).rawValue)
    }

    private mutating func endRound(at end: Date, into transcript: inout History.Transcript) {
        settleReply(into: &transcript)
        recap.answeredAt = end
        round = nil
    }

    mutating func compacted(_ entry: History.Entry, into transcript: inout History.Transcript) {
        cache.rebuilt = true
        transcript.add(self, entry, role: .system, text: ChatNotice.compacted.rawValue)
    }

    private mutating func settleReply(into transcript: inout History.Transcript) {
        guard let reply else { return }
        let current = round ?? Round(startedAt: nil)
        transcript.add(
            self, History.Entry(id: reply.id, seq: reply.seq, at: reply.at), role: .pi, text: reply.text, tools: transcript.landed(current.tools.summary()),
            roundStartedAt: current.startedAt)
        recap = Recap(
            lastPrompt: recap.pendingPrompt ?? recap.lastPrompt, lastReply: History.clip(reply.text, .max)?.clippedReply(Recap.replyLimit), pendingPrompt: nil,
            answeredAt: recap.answeredAt)
        self.reply = nil
    }
}
#endif
