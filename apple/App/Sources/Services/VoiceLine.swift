#if os(macOS)
import Foundation

/// 替 Cue 听和说的那一头，一通电话一份、不复用：听到的整句话经 `delegation` 交上来，回复经 `send` 交下去念。
/// `VoiceCall` 只管请求、回复与结局，不认得对面是谁：Codex 实时语音是 `CodexLine`，系统语音是 `SystemLine` 与手机来电的 `RemoteSystemLine`。
protocol VoiceLine: AnyObject {
    /// 声音在这台上；不在的是手机打来的
    var isHere: Bool { get }
    var supportsMute: Bool { get }
    /// 回复边写边念（写完一句交一句）；不然等整条写完
    var readsAhead: Bool { get }
    /// 开始接通；成败与此后听到、念出的都经 `received` 报回
    func connect(_ received: @escaping (VoiceLineEvent) -> Void)
    /// 可以说话了，声音在这台的响一声
    func ready(sounds: Bool)
    func send(_ readout: VoiceReadout) async throws
    func setMuted(_ muted: Bool) async throws
    func close() async
}

enum VoiceLineEvent {
    /// 接通了，可以说话
    case started
    case turn(id: String, assistant: Bool, done: Bool, text: String)
    case delegation(VoiceDelegation)
    case sound(VoiceSound.Event)
    case usage(audioMs: Int)
    case failed(VoiceCall.Failure)
    /// 只给验收日志的节点
    case mark(String)
}

/// 你说的一句话，交给 Cue 去办。`turn` 是它出自的那次开口。
struct VoiceDelegation: Equatable {
    let id: String
    let turn: String?
    let text: String

    /// 同一句又交了一遍：Codex 等结果等久了会把同一次开口换个编号、字不变（标点可能变）再交一次（实测约隔 5 秒）
    func repeats(_ other: VoiceDelegation) -> Bool {
        id == other.id || turn != nil && turn == other.turn && text.bareWords == other.text.bareWords
    }
}

enum VoiceReadout: Equatable {
    case reply(delegation: String, text: String)
    case say(String)

    var text: String { switch self { case .reply(_, let text), .say(let text): text } }
}
#endif
