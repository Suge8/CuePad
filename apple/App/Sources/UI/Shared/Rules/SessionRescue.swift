import CueStore
import Foundation

nonisolated enum SessionRescue: Hashable {
    case usage(URL), retry, compact

    static func of(_ session: SessionState) -> Self? {
        if let url = session.usageURL { return .usage(url) }
        if session.canRetry { return .retry }
        return nil
    }
}

extension Workspace {
    func compact(_ session: SessionAddress) {
        speak("/compact", to: .session(session, mode: .command))
    }
}
