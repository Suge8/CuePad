import Foundation

nonisolated enum CueBeat: String, Codable, Sendable, CaseIterable {
    case resting
    case hearing
    case thinking
    case delegating
    case waiting
    case done
    case failed
    case away

    /// 全身的那张（`pose`）离开时淡一半
    var poseOpacity: Double { self == .away ? 0.5 : 1 }

    /// 全身的那张叫什么：Cue 页的天空上画 "cue-stage-" 接它（`CueSky`，200pt），锁屏的实时活动画 "cue-pose-" 接它（`CuePoses`，同一张缩到 140pt：
    /// 实时活动里比那一块还大的图系统可能不画）。
    var pose: String {
        switch self {
        case .resting, .hearing: "idle"
        case .thinking, .failed: "think"
        case .delegating: "wave"
        case .waiting: "offer"
        case .done: "jump"
        case .away: "sleep"
        }
    }

    func composing(_ drafting: Bool) -> CueBeat { drafting && self == .done ? .resting : self }
}
