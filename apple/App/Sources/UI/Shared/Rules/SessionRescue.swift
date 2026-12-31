import CueStore
import Foundation

/// 出错停下的会话，就地能做的那一下。断在源头的由那台 Mac 自己接，接了很久没接上的才给；换模型在会话页上。
nonisolated enum SessionRescue: Hashable {
    case retry, compact

    static func of(_ session: SessionState) -> Self? {
        guard session.state == .known(.error) else { return nil }
        if session.halt != nil { return session.fault?.stuck == true ? .retry : nil }
        return switch session.fault?.kind {
        case .full: .compact
        case .model, .refused: nil
        default: .retry
        }
    }
}

extension Workspace {
    func compact(_ session: SessionAddress) {
        speak("/compact", to: .session(session, mode: .command))
    }
}
