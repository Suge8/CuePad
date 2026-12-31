import CueStore
import Foundation

struct LoginAsk: Identifiable, Equatable {
    let id = UUID()
    let host: String
    let source: Fault.Source
}

extension Workspace {
    /// 点那张卡就做它写的那件事：登录当场去登；别的进停在这里的头一条，在那里换模型、重试。
    func enter(_ outage: Outage) {
        if outage.id.kind == .login { return logIn(outage.fault.source, on: outage.id.host) }
        if let session = outage.sessions.first { openSession(session.id, sessionID: session.sessionID) } else { show(.cue) }
    }

    /// 就在那台 Mac 上时开它自己的登录，别的设备上请那台 Mac 给登录页（`LoginPanel`）
    func logIn(_ source: Fault.Source, on host: String) {
        #if os(macOS)
        if host == services.hostID { return attempt { try await self.services.logIn(source) } }
        #endif
        login = LoginAsk(host: host, source: source)
    }
}
