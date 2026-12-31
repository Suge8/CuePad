#if DEBUG
import CueStore
import Foundation

/// `-CuePadOutage` 的几种
nonisolated enum DemoOutage: String, Decodable {
    case login, many, relayed, offline, busy, stuck, quota, spent, model, full, other

    var sessions: [String] {
        switch self {
        case .many, .relayed, .stuck: ["migrate", "gateway", "keychain"]
        case .offline, .busy: ["migrate", "gateway", "keychain", "review", "atlas"]
        default: ["migrate"]
        }
    }

    private var claude: Fault.Source { Fault.Source(agent: .claudeCode, provider: "claude", gateway: self == .relayed ? "magpie" : nil) }

    var fault: Fault {
        switch self {
        case .login, .many, .relayed: Fault(.login, at: claude)
        case .offline: Fault(.offline, at: claude)
        case .busy: Fault(.busy, at: claude)
        case .stuck: Fault(.busy, at: claude, stuck: true)
        case .quota: Fault(.quota, at: claude, until: .now.addingTimeInterval(7800))
        case .spent: Fault(.quota, at: claude)
        case .model: Fault(.model, at: claude)
        case .full: Fault(.full, at: claude)
        case .other: Fault(.other, at: claude)
        }
    }

    var detail: String {
        switch self {
        case .login, .many: "OAuth token has expired. Please obtain a new token or refresh your existing token."
        case .relayed: "Claude Code: Claude Code could not authenticate this account; sign in again in magpie"
        case .offline: "getaddrinfo ENOTFOUND api.anthropic.com"
        case .busy, .stuck: "Overloaded"
        case .quota: "You've hit your session limit · resets 4:10pm"
        case .spent: "Your credit balance is too low to access the Anthropic API."
        case .model: "There's an issue with the selected model (claude-opus-5-6). It may not exist or you may not have access to it."
        case .full: "prompt is too long: 208310 tokens > 200000 maximum"
        case .other: "Tool result could not be submitted. Please try running this command again."
        }
    }
}

extension DebugScene {
    static func breakIfAsked(_ store: CueStore) async throws {
        guard let outage = args.outage else { return }
        let recorder = demoRecorder(store, minInterval: .zero)
        for id in outage.sessions {
            _ = try await recorder.update(
                sessionID: id, state: .error, detail: outage.detail, fault: outage.fault, title: id, directory: id,
                times: SessionTimes(stateSince: .now.addingTimeInterval(-300), busySince: nil), modelState: demoModels(for: .claudeCode, fast: nil), agent: .claudeCode)
        }
    }
}
#endif
