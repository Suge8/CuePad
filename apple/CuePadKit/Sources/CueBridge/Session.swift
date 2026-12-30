#if os(macOS)
import CueStore
import Foundation

public struct Session: Identifiable, Sendable, Equatable {
    public let id: String
    public let sessionID: String
    public let agent: AgentKind
    /// 首条消息落盘前该文件还不存在；`--no-session` 时为 nil，OpenCode 的会话在它的数据库里，也为 nil。
    public let sessionFile: URL?
    public let pid: Int32
    public let cwd: URL
    public internal(set) var state: WorkState
    public internal(set) var upgrading = false
    /// 进程在，他睡着时选的设置还没换上：还不算醒（`Bridge.wake`）
    public internal(set) var waking = false
    public internal(set) var detail: String? = nil
    public internal(set) var errorMessage: String? = nil
    public var failure: FailureKind? { state == .error ? ErrorSummary(errorMessage ?? "").failure : nil }
    /// 进程自己从什么时候起是这个状态；会话停在哪一刻读 `snapshot`
    var stateSince: Date
    public internal(set) var busySince: Date? = nil
    public internal(set) var turnStartedAt: Date? = nil
    public internal(set) var turnOpener: TurnOpener? = nil
    /// 在办的斜杠命令，模型还没干活：Agent 可能自己就办完（/compact），还不算说了一句、不算它开了一轮（`turnOpener` 不变）
    public internal(set) var command: TurnOpener? = nil
    /// 交出去了、它还没回话的那句（或那条命令）：随时会接手（`HostedTurns.hand`）
    var handed: TurnOpener? = nil
    /// 有活在办，或有一句随时会接手
    var occupied: Bool { state.hasPendingWork || handed != nil }
    /// 那活是谁的
    var owner: TurnOpener? { handed ?? command ?? turnOpener }
    public internal(set) var name: String? = nil { didSet { named = SessionName.display(name: name, firstMessage: firstMessage) } }
    public internal(set) var firstMessage: String? = nil {
        didSet {
            if let firstMessage, firstMessage.count > SessionName.firstMessageLimit { self.firstMessage = SessionName.clipped(firstMessage) }
            named = SessionName.display(name: name, firstMessage: firstMessage)
        }
    }
    private var named: String?
    public internal(set) var question: Question? = nil
    public internal(set) var launchToken: String? = nil
    public internal(set) var subagents: [SubagentState] = []
    public var confirmsFromHistory: Bool { agent.confirmsFromHistory }
    /// 同一个投送编号再交一次，它认得出、不会再开一轮
    public internal(set) var takesAgain = false
    public internal(set) var model: ModelOption? = nil
    public internal(set) var thinking: Open<ThinkingLevel>? = nil
    public internal(set) var fast: Bool? = nil
    public internal(set) var availableModels: [ModelOption] = []
    public internal(set) var proofs: [PiProof] = []
    public internal(set) var context: ContextUsage? = nil
    public internal(set) var commands: [SlashCommand] = []

    public var modelState: ModelState { ModelState(model: model, thinking: thinking, fast: fast, models: availableModels) }

    public var capabilities: AgentCapabilities { .of(agent, model: model) }

    /// 接上它之前停在哪。进程起来、接上都不是会话停下：它还歇在接上时报的那一段（`reported`），就还停在这里（`snapshot`）
    private struct Stop: Equatable {
        var state: WorkState
        var detail: String?
        var failure: FailureKind?
        var since: Date
        var reported: Date
    }
    private var stop: Stop?

    /// 从资料库里记着的那一行接着：在忙、在等你的接着原来的计时，停着的记下那一停。
    mutating func carryOn(from row: SessionState) {
        guard let before = row.state.known else { return }
        if state.hasPendingWork || before.hasPendingWork {
            guard before.phase == state.phase else { return }
            (stateSince, busySince) = (row.stateSince, row.busySince ?? busySince)
        } else if turnStartedAt == nil {
            stop = Stop(state: before == .ended ? .settled : before, detail: row.detail, failure: row.failure?.known, since: row.stateSince, reported: stateSince)
        }
    }

    /// 第一条消息之前不建会话文件；不用会话文件的（OpenCode）一建就算。
    public var spoke: Bool {
        agent.facts.sessionFiles == nil || sessionFile.map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? false
    }

    public func snapshot(title: String, projectID: UUID?) -> SessionSnapshot {
        var snapshot = SessionSnapshot(sessionID: sessionID, state: state, times: SessionTimes(stateSince: stateSince, busySince: busySince))
        snapshot.detail = detail
        snapshot.failure = failure
        snapshot.title = title
        snapshot.directory = cwd.path(percentEncoded: false)
        snapshot.projectID = projectID
        snapshot.question = question
        snapshot.turnStartedAt = turnStartedAt
        snapshot.turnOpener = turnOpener
        snapshot.launchToken = launchToken
        snapshot.hosted = true
        snapshot.subagents = subagents
        snapshot.modelState = modelState
        snapshot.context = context
        snapshot.commands = commands
        snapshot.agent = agent
        if let stop, state == .settled, stateSince == stop.reported {
            (snapshot.state, snapshot.detail, snapshot.failure) = (stop.state, stop.detail, stop.failure)
            snapshot.times = SessionTimes(stateSince: stop.since, busySince: nil)
        }
        return snapshot
    }

    public var displayName: String { named ?? "" }
}

extension Session {
    static func bridgeID(sessionID: String, pid: Int32) -> ID { "\(sessionID).\(pid)" }
}

public enum SessionName {
    public static let firstMessageLimit = 200

    static func clipped(_ text: String) -> String { String(text.prefix(firstMessageLimit)) }

    /// 会话名：Agent 或他起的名字，没有就用第一句话；都没有是空的（还没起名），不拿目录名、项目名占位：
    /// 库里存的是名字，没名字的会话显示什么由显示它的那一处定。
    public static func display(name: String?, firstMessage: String?) -> String {
        [name, firstMessage.map { SkillCall.shown(AgentNote.removed(from: withoutImageNotes($0))) }].lazy
            .compactMap { $0.map { singleLine(AttachmentFiles.namingAgentLines(in: $0)) } }.first { !$0.isEmpty } ?? ""
    }

    public static func firstMessage(_ text: String) -> String? {
        let trimmed = SkillCall.shown(AgentNote.removed(from: text)).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : clipped(trimmed)
    }


    /// Pi 把图片缩小或转格式后，在你的话末尾加给模型看的说明行（`[Image: original …]`、`[Image converted from …]`）：CuePad 里一律不显示，
    /// 会话名、对话、摘要都经这里去掉。按行首认：扩展给的首条消息被截断时说明行可能不完整。
    public static func withoutImageNotes(_ text: String) -> String {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        while let last = lines.last, last.allSatisfy(\.isWhitespace) { lines.removeLast() }
        guard let last = lines.last, isImageNote(last) else { return text }
        while let last = lines.last, isImageNote(last) { lines.removeLast() }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isImageNote(_ line: Substring) -> Bool {
        line.hasPrefix("[Image: original ") || line.hasPrefix("[Image converted from ")
    }

    private static func singleLine(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { $0.value < 0x20 || $0.value == 0x7F ? " " : $0 }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum SessionEndReason: Sendable, Equatable {
    case disconnected
    case closed(reason: String)

    public static let reload = SessionEndReason.closed(reason: "reload")
}

extension Session {
    /// 同一刻的它，名字换成 `name`：一轮停下压到标题对齐之后才记下时，带上对齐后的名字（App 的 `aligningTitlesAtStop`）。
    public func renamed(_ name: String?) -> Session {
        var copy = self
        copy.name = name
        return copy
    }
}

public enum SessionChange: Sendable, Equatable {
    case appeared(Session)
    case stateChanged(Session, from: WorkState)
    case infoChanged(Session)
    case ended(Session, reason: SessionEndReason)
    case quota(QuotaReport)

    var waking: Bool {
        switch self {
        case .appeared(let session), .stateChanged(let session, _), .infoChanged(let session), .ended(let session, _): session.waking
        case .quota: false
        }
    }
}

public struct MessageImage: Sendable, Equatable {
    public var mimeType: String
    public var data: Data
    public init(mimeType: String, data: Data) {
        self.mimeType = mimeType
        self.data = data
    }

    var dataURL: String { "data:\(mimeType);base64,\(data.base64EncodedString())" }
}

public enum SendPolicy: Sendable, Equatable {
    /// 在跑就停下那一轮，以这句开新一轮
    case user
    /// 从不打断：在跑就并进那一轮，做完手上这一步读到，开轮者不变；歇着才由它开新一轮。这会儿并不进去就不交（`RejectReason.busy`）
    case cue
    /// 叫它来帮忙的那条说的（`cuepad call`）：它手上有活时不交，那是他直接对它说的一轮，或它自己接着做的，都不打断。
    case caller
}

/// 一句话交出去成了什么：开了新一轮，或并进了在跑的那一轮
public enum SendOutcome: Sendable { case opened, joined }

public struct SessionMessage: Sendable, Equatable {
    public var text: String
    public var images: [MessageImage]
    public var deliveryID: String?
    public var policy: SendPolicy
    public init(text: String, images: [MessageImage] = [], deliveryID: String? = nil, policy: SendPolicy = .user) {
        self.text = text
        self.images = images
        self.deliveryID = deliveryID
        self.policy = policy
    }

    var opener: TurnOpener? { deliveryID.flatMap(UUID.init(uuidString:)).map { TurnOpener(delivery: $0, cue: policy == .cue) } }
}

public enum BridgeError: Error, Equatable {
    case insecureSocketDirectory(String)
    case socketDirectoryTooLong
    case unknownSession(String)
    case sessionEnded
    case ackTimeout
    case rejected(String)
    case unknownModel(AgentKind)
    case refused(String)
    case notSwitched(ShownText)
    case upgradingExtension
    case operationStarted(ShownText)
    case unsupported
    case notEnded
}

enum RejectReason: String {
    case empty
    case unknownCommand = "unknown_command", missingArgument = "missing_argument"
    case noPrompt = "no_prompt", stalePrompt = "stale_prompt", badAnswer = "bad_answer"
    case noAuth = "no_auth"
    case nothingToRetry = "nothing_to_retry"
    /// 扩展 86 之前不收 Cue 中途说的话：在跑的 Pi 会话歇下、换上新扩展之前还会这样回
    case unconfirmedTurn = "unconfirmed_turn", userTurn = "user_turn"
    case previousTurnRunning = "previous_turn_running", stopped
    case noTurn = "no_turn"
    case busy
    case compacting

    var shown: String.LocalizationValue? {
        switch self {
        case .empty, .noTurn: nil
        case .previousTurnRunning: "上一轮没有停下，消息未发出"
        case .stopped: "会话已停下，消息未发出"
        case .busy, .userTurn, .unconfirmedTurn: "它正忙，这次请求未成功"
        case .compacting: "正在压缩上下文，无需重复操作"
        case .noPrompt, .stalePrompt: "这个问题已回答或已失效"
        case .badAnswer: "回答与问题不匹配"
        case .noAuth: "这个模型的服务商还没有在这台 Mac 上登录或配置密钥"
        case .unknownCommand: "这个会话不支持该命令（可能已移除，或只能在终端里使用）"
        case .missingArgument: "这个命令需要带上参数"
        case .nothingToRetry: "没有可重试的内容：会话正在工作，或上一轮没有出错"
        }
    }
}

extension BridgeError {
    static func rejected(_ reason: RejectReason) -> BridgeError { .rejected(reason.rawValue) }

    public var definitelyNotHanded: Bool {
        switch self {
        case .unknownSession, .unsupported, .unknownModel, .refused, .notSwitched: true
        case .rejected(let reason): RejectReason(rawValue: reason) != nil
        default: false
        }
    }
}

extension BridgeError: ShownError {
    private static let failedPrefix = "failed: "

    /// Agent 回的拒绝原因，去掉协议里的前缀
    var plain: String {
        guard case .rejected(let reason) = self else { return "\(self)" }
        return reason.hasPrefix(Self.failedPrefix) ? String(reason.dropFirst(Self.failedPrefix.count)) : reason
    }

    public var shown: String.LocalizationValue {
        switch self {
        case .insecureSocketDirectory(let path): "Agent 连接目录 \(path) 不安全：必须属于当前用户且权限为 0700"
        case .socketDirectoryTooLong: "Agent 连接目录的路径太长"
        case .unknownSession: "这个 Agent 会话已经结束"
        case .upgradingExtension: DeliveryPreparation.upgrading.value
        case .operationStarted(let reason): "会话操作已经开始，结果尚未确认：\(reason.embedded)"
        case .unsupported: "这个 Agent 会话不支持这样操作"
        case .notEnded: "未确认会话是否已结束"
        case .sessionEnded: "与 Agent 的连接已断开，操作结果尚未确认"
        case .ackTimeout: "尚未收到 Agent 的确认；操作可能已经执行，不会自动重试"
        case .unknownModel(let agent): "\(agent.name) 里没有这个模型"
        case .refused(let reason): ShownText.verbatim(reason).value
        case .notSwitched(let reason): "更换模型设置失败，消息未发出：\(reason.embedded)"
        case .rejected(let reason):
            if let shown = RejectReason(rawValue: reason)?.shown { shown }
            else if reason.hasPrefix(Self.failedPrefix) { ShownText.verbatim(plain).value }
            else { "Agent 没有接受：\(reason)" }
        }
    }
}
#endif
