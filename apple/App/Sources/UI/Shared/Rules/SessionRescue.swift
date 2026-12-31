import CueStore
import Foundation

/// 出错停下的会话能就地做的几下，按该先做哪一下排；会话页摆全，看板的卡只摆头一颗画得成图标的（`onCard`）。
nonisolated enum SessionRescue: Hashable {
    case logIn(Fault.Source)
    case retry, compact, model
    /// 同一家换模型多半也用不了：交给新会话换一家接着做
    case handOver

    /// `needsYou`：断在源头的，要不要他动手（`SessionShown.Status.halted`）；等得起的由那台 Mac 自己接
    static func of(_ session: SessionState, needsYou: Bool) -> [Self] {
        guard session.state == .known(.error) else { return [] }
        let stuck: [Self] = session.fault?.stuck == true ? [.retry] : []
        return switch session.fault?.kind {
        case .login: [.logIn(session.fault!.source)] + stuck + [.model]
        // 叫来帮忙的不交：任务在叫它的那条手里，交出去会把它拿走
        case .quota: stuck + [.model] + (needsYou && session.calledBy == nil ? [.handOver] : [])
        case .busy, .offline: needsYou ? [.retry, .model] : []
        case .model, .refused: [.model]
        case .full: [.compact]
        case .truncated, .other, nil: [.retry]
        }
    }

    var onCard: Bool { self == .retry || self == .compact }
}

extension Workspace {
    func compact(_ session: SessionAddress) {
        speak("/compact", to: .session(session, mode: .command))
    }
}
