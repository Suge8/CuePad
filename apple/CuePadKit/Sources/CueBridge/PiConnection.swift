#if os(macOS)
import CueStore
import Foundation

@MainActor
final class PiConnection: SessionLink {
    let connection: SocketConnection
    let file: SocketDirectory.FileIdentity
    weak var bridge: Bridge?
    var id: Session.ID?
    let replies: PendingReplies<String, PiWire.Ack>
    var nextCommand = 0
    var bye: PiWire.Bye?
    var rejected = false
    var exitWatcher: ProcessExitWatcher?
    /// 握手时报的扩展版本
    var extensionVersion = 0
    /// 接上时扩展报的起点，与桥定下的（`Bridge.attach`）。压缩完扩展会回到它自己那个起点（`beforeCompaction`），说的还是同一停
    var standing: (reported: Date, since: Date)?

    init(connection: SocketConnection, file: SocketDirectory.FileIdentity, bridge: Bridge) {
        self.connection = connection
        self.file = file
        self.bridge = bridge
        replies = PendingReplies(timeout: AgentTimeouts.ack, timing: bridge.timing, timeoutError: BridgeError.ackTimeout)
    }

    var session: Session? { id.flatMap { bridge?.session(id: $0) } }

    func since(_ reported: Date) -> Date { standing.flatMap { $0.reported == reported ? $0.since : nil } ?? reported }

    func send(_ message: SessionMessage, in _: Session.ID) async throws -> SendOutcome {
        try await request { try PiWire.sendCommand(id: $0, message) }.joined == true ? .joined : .opened
    }

    func remind(_ note: String, in _: Session.ID) async throws { _ = try await request { try PiWire.remindCommand(id: $0, note) } }

    func command(_ line: String, opener: TurnOpener?, in _: Session.ID) async throws {
        _ = try await request { try PiWire.slashCommand(id: $0, line: line, opener: opener) }
    }

    func end(_: Session.ID) async throws { _ = try await request { try PiWire.bare("end", id: $0) } }

    func abort(_: Session.ID) async throws { _ = try await request { try PiWire.bare("abort", id: $0) } }

    func retry(_: Session.ID) async throws { _ = try await request { try PiWire.bare("retry", id: $0) } }

    func answer(_ answer: AnswerValue, to promptID: String, in _: Session.ID) async throws {
        _ = try await request { try PiWire.answerCommand(id: $0, promptID: promptID, answer) }
    }

    func configure(_ config: SessionConfig, in _: Session.ID) async throws {
        let key = config.model ?? session?.model?.key
        let levels = session?.availableModels.first { $0.key == key }?.thinkingLevels ?? []
        let thinking = config.thinking?.clamped(to: levels)
        _ = try await request { try PiWire.configCommand(id: $0, model: config.model, thinking: thinking, fast: config.fast, name: config.name) }
    }

    func offerUpgrade(from version: Int) {
        guard version != PiExtensionBundle.version else { return }
        connection.write(PiWire.upgrade)
    }

    func writesLines(_: Session.ID) -> Bool { extensionVersion >= PiWire.linesExtension }

    func write(_ line: OneLiner, from text: String, in _: Session.ID) async throws -> String {
        // 模型自己的时限由扩展掐（`timeoutMs`），这里多留一份收发的
        try await request(allowing: line.budget + AgentTimeouts.ack) { try PiWire.lineCommand(id: $0, line, text: text) }.line ?? ""
    }

    func refreshQuota() async throws { _ = try await request { try PiWire.bare("quota", id: $0) } }

    private func request(allowing: Duration? = nil, encode: (String) throws -> Data) async throws -> PiWire.Ack {
        guard let session else { throw BridgeError.sessionEnded }
        guard !session.upgrading else { throw BridgeError.upgradingExtension }
        nextCommand += 1
        let commandID = "c\(nextCommand)"
        let data = try encode(commandID)
        let ack = try await replies.request(commandID, allowing: allowing) { connection.write(data) }
        guard !ack.ok else { return ack }
        throw ack.error == "unknown_model" ? BridgeError.unknownModel(.pi) : BridgeError.rejected(ack.error ?? "unknown")
    }
}

#endif
