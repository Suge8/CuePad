import CueStore
import CueSync
import Foundation

/// 他说的一句还没读到时此刻的样子，由 `Speech.trip` 推出；读到了就没有。水滴（`DropTray`）与对话里的气泡（`SpeechBubble`）都只读它。
nonisolated enum SpeechStage: Hashable {
    case underway
    /// 连不上 iCloud，还在这台上
    case offline
    /// Cue 的 Mac 睡着
    case asleep
    case preparing(String)
    /// 送到了，对方做完手上这一步才读
    case queued
    case unconfirmed(String)
    case failed(String)

    var failed: Bool { if case .failed = self { true } else { false } }

    /// 停在这台上等连上、等那台 Mac 醒：自己会走，跟在那句话后面一个记号就够（`SpeechMark`）
    var waits: Bool { self == .offline || self == .asleep }

    /// 底下写不写字（`SpeechNote`）：等着的只在要他动手才走得成时写
    func speaks(_ sync: SyncStatus) -> Bool {
        switch self {
        case .underway, .asleep: false
        case .offline: sync.needsYou
        case .preparing, .queued, .unconfirmed, .failed: true
        }
    }
}

nonisolated extension Said {
    /// 对方在忙时排不排队：对会话说的问那个会话，对 Cue 说的看它手上这一轮是不是在这句之前就开始了（`CueWatch.busySince`）
    func stage(at moment: Speech.Moment, session: SessionState? = nil, cueBusySince: Date? = nil) -> SpeechStage? {
        let trip = trip(at: moment)
        switch trip {
        case .sending where !moment.reaches(host): return .offline
        case .sending, .sent:
            guard case .cue(let message, let host) = self else { return queues(in: session) ? .queued : .underway }
            if let host, moment.knowsAsleep(host) { return .asleep }
            return (trip == .sent || moment.isLocal(host)) && cueBusySince.map { $0 < message.writtenAt } == true ? .queued : .underway
        case .preparing(let reason): return .preparing(reason)
        case .unconfirmed(let reason): return .unconfirmed(reason)
        case .failed(let failure): return .failed(failure.text)
        case .delivered:
            // 对会话说的，落进对话才算读到，那时这条请求就不在途中了（`Chat.outgoing`）
            guard case .request = self else { return nil }
            return queues(in: session) ? .queued : .underway
        }
    }

    private func queues(in session: SessionState?) -> Bool {
        if case .request(let request) = self { session?.queues(request) == true } else { false }
    }
}

nonisolated extension Speech.Failure {
    var text: String { switch self { case .reported(let reason): reason } }
}
