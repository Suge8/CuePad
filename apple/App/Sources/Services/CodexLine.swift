#if os(macOS)
import CueBridge
import CueStore
import Foundation

/// Codex 实时语音：声音走 WebRTC（`VoicePeer`；手机打来的由手机自己连，这边是 `VoiceRemoteMedia`），委派与朗读走控制连接（`VoiceWire`）。
/// 依次取凭证、建通话、接声音、接控制连接，控制连接说开始了才算接通。
final class CodexLine: VoiceLine {
    struct Dependencies {
        var access: () async throws -> CodexAccess
        var media: (VoiceSound.Source) -> any VoiceMedia = { VoicePeer(source: $0) }
        var createCall = VoiceWire.createCall
        var control: (String, CodexAccess, UUID, @escaping (Result<VoiceLineEvent, VoiceWire.SidebandClosed>) -> Void) -> any VoiceControl = {
            VoiceWire.Channel(call: $0, access: $1, session: $2, received: $3)
        }
    }

    private let dependencies: Dependencies
    private let media: any VoiceMedia
    private let session: UUID
    private let profile: () async throws -> CueProfile
    private var received: (VoiceLineEvent) -> Void = { _ in }
    private var connecting: Task<Void, Never>?
    private var prepared: (call: VoiceWire.Call, access: CodexAccess)?
    private var control: (any VoiceControl)?
    /// 上次交过来之后你又出过声：照本机听到的响声记，服务端要晚 1 秒多才报开口（实测），等它报就漏掉说完就挂的短句
    private var unhanded = false
    private var loud = false
    private var latest: VoiceDelegation?
    private var handed: AsyncStream<Void>.Continuation?
    /// 话音刚落就挂断，实测 0.4–1.8 秒交到
    private static let lastWords: Duration = .milliseconds(2500)

    init(_ dependencies: Dependencies, session: UUID, media: any VoiceMedia, profile: @escaping () async throws -> CueProfile) {
        self.dependencies = dependencies
        self.session = session
        self.media = media
        self.profile = profile
    }

    var isHere: Bool { media.isHere }
    var supportsMute: Bool { media.supportsMute }
    let readsAhead = false

    func connect(_ received: @escaping (VoiceLineEvent) -> Void) {
        self.received = received
        media.onEvent = { [weak self] in self?.heard($0) }
        connecting = Task { [weak self, dependencies, media, session, profile] in
            do {
                let access = try await dependencies.access()
                try Task.checkCancellation()
                let offer = try await media.offer()
                try Task.checkCancellation()
                let cue = try await profile()
                try Task.checkCancellation()
                let call = try await dependencies.createCall(offer, Self.identity(name: cue.name), cue.codexVoice, access, session)
                try Task.checkCancellation()
                self?.prepared = (call, access)
                received(.mark("call usedPercent=\(call.usedPercent.map { "\($0)" } ?? "-")"))
                try await media.accept(answer: call.answer)
            } catch { if !Task.isCancelled { received(.failed(Self.failure(error))) } }
        }
    }

    private func heard(_ event: VoiceSound.Event) {
        if case .level(.input, let loud, _) = event {
            self.loud = loud
            if loud { unhanded = true }
        }
        guard event == .connected else { return received(.sound(event)) }
        guard control == nil, let prepared else { return }
        received(.mark("media"))
        control = dependencies.control(prepared.call.id, prepared.access, session) { [weak self, received] result in
            switch result {
            case .success(let event):
                self?.follow(event)
                received(event)
            case .failure(let closed):
                self?.handed?.finish()
                received(.failed(.closed(closed.reason)))
            }
        }
    }

    private func follow(_ event: VoiceLineEvent) {
        switch event {
        case .turn(_, assistant: false, let done, _): unhanded = !done || loud
        case .delegation(let delegation):
            // 旧的又交一遍，不是在等的那句
            if let latest, delegation.repeats(latest) { return }
            (latest, unhanded) = (delegation, loud)
        default: return
        }
        if !unhanded { handed?.finish() }
    }

    func ready(sounds: Bool) { media.ready(sounds: sounds) }

    func send(_ readout: VoiceReadout) async throws {
        guard let control else { throw CancellationError() }
        try await control.send(readout)
    }

    func setMuted(_ muted: Bool) async throws { try await media.setMuted(muted) }

    /// 挂断：声音当即关掉。刚说的那句对方还没交过来时，留着控制连接等它，不再收声也会交（实测）。
    /// 手机打来的声音不经这台，不知道有没有刚说的，一律等
    func close() async {
        connecting?.cancel()
        await media.close()
        loud = false
        if control != nil, unhanded || !isHere {
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            handed = continuation
            _ = try? await VoiceOperationScope().perform(within: Self.lastWords) { for await _ in stream {} }
        }
        control?.close()
    }

    private static func failure(_ error: Error) -> VoiceCall.Failure {
        VoiceCall.log.error("codex voice not connected: \(String(describing: error), privacy: .public)")
        return switch error {
        case CodexAccessError.notInstalled: .issue(.codexNotInstalled)
        case CodexAccessError.signedOut, VoiceWire.Failure.signedOut: .issue(.signedOut)
        case CodexAccessError.unresponsive: .issue(.codexUnresponsive)
        case VoiceWire.Failure.notAllowed(let status): .issue(.notAllowed(status: status))
        case VoiceWire.Failure.server(let status, _): .issue(.server(status: status))
        case VoiceWire.Failure.malformed: .issue(.server(status: nil))
        default: VoiceCall.failure(error)
        }
    }

    /// 实时模型唯一的一条开发者消息（`initial_items`）：会话的 `instructions` 字段实测不生效（要它只说法语照样说中文、自称 ChatGPT），所以不发。
    /// 委派与播报靠服务端默认行为；往开发者消息里加规则（#105）或任务、灵感标题作背景（#109）都会让英文建任务不再委派并谎称已办好，背景越长越重，不要加。
    /// 不给头衔：写成 the user's assistant 时它自称“助手”；把三种问法与 answer as name 换成 when asked about yourself 时，“能做什么”会自称 ChatGPT（#128 对照）。
    static func identity(name: String) -> String {
        """
        You are \(name) in CuePad: you capture the user's ideas, manage their tasks and direct the agents on their Mac. \
        When asked who you are, your name or what you can do, answer as \(name) with this role, never as an assistant. \
        Never say you are ChatGPT, OpenAI or any underlying model, and never mention a backend.
        """
    }
}

protocol VoiceControl: AnyObject {
    func send(_ outgoing: VoiceReadout) async throws
    func close()
}
#endif
