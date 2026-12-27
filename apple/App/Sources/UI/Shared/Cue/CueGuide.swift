import CueStore
import CueSync
import SwiftUI

/// Cue 还不能听你说话时，由它自己开口带你接好：此刻卡在哪一步全由库与同步状态推出来（`of`），不另记走到了第几步；
/// 每一步它说哪几句（`lines`），右边给你哪一下由 `CueWelcome` 按步子排。
enum CueGuide: Equatable {
    case ready
    case waiting(String)
    /// 没有 Mac 时是有几台、还没定在哪台：给你挑。
    case enable(CueSettings.Host?)
    #if os(iOS)
    case offline(SyncStatus)
    case install
    case agents(mac: String)
    #endif

    struct Line: Hashable {
        let text: String
        var detail: String?
        var busy = false
        var failed = false
    }

    static func of(_ settings: CueSettings, here: String?, canHear: Bool, services: AppServices) -> CueGuide {
        if canHear { return .ready }
        #if os(iOS)
        let sync = services.syncing.state
        if !sync.reachesMac { return .offline(sync.status) }
        #endif
        if let why = settings.gate(services).waitingReason { return .waiting(why) }
        let host = settings.primaryHost(here: here)
        #if os(iOS)
        guard let mac = settings.macs.first else { return .install }
        if settings.macs.allSatisfy(\.brains.isEmpty) { return .agents(mac: mac.shownName) }
        if let host, !host.usable { return .agents(mac: host.name) }
        #endif
        return .enable(host)
    }

    /// `intro`：空着的 Cue 页，打个招呼从头说；不然（已有对话、它停着）只说最后那句。
    func lines(name: String, intro: Bool) -> [Line] {
        let said = said
        if intro { return [Line(text: String(localized: "嗨，我是 \(name)。"))] + said }
        if case .enable(let host) = self, host?.usable != false { return [Line(text: String(localized: "启用我，继续工作。"))] }
        return said.suffix(1)
    }

    private var said: [Line] {
        switch self {
        case .ready:
            [Line(text: String(localized: "要做什么，直接跟我说。"))]
        case .waiting(let why):
            [Line(text: why, busy: true)]
        case .enable(let host?) where host.isHere && !host.usable:
            [Line(text: String(localized: "我通过 Agent 完成工作。")), Line(text: String(localized: "先在这台 Mac 上接入一个吧。"))]
        case .enable(let host?):
            #if os(iOS)
            [Line(text: String(localized: "「\(host.name)」已接入 \(host.note)。")), Line(text: String(localized: "要我在那里开始吗？需要你决定时，我会通知你。"))]
            #else
            [Line(text: host.isHere ? String(localized: "告诉我想做什么，我来做；需要你决定时再找你。") : String(localized: "要我在「\(host.name)」上开始吗？"))]
            #endif
        case .enable(nil):
            [Line(text: String(localized: "你有多台 Mac，请选一台让我运行。"))]
        #if os(iOS)
        case .offline(let status):
            [Line(text: String(localized: "我在你的 Mac 上运行，通过 iCloud 连接你的设备。")), Line(text: SyncSummary(status).title, detail: SyncSummary(status).detail)]
        case .install:
            [Line(text: String(localized: "我在你的 Mac 上运行，替你照看 Agent。")), Line(text: String(localized: "在 Mac 上安装 CuePad，登录同一个 iCloud，就能找到我。"))]
        case .agents(let mac):
            [Line(text: String(localized: "找到了「\(mac)」，但上面还没有可用的 Agent。")),
             Line(text: String(localized: "在那台 Mac 的 CuePad 里安装并登录一个 Agent，比如 Claude Code 或 Codex。"))]
        #endif
        }
    }
}

extension CueSettings {
    /// 不用挑就知道该在哪台启用：只有一台、之前定过、或就是这台 Mac。
    func primaryHost(here: String?) -> Host? {
        let hosts = hosts(here: here)
        guard hosts.count == 1 || profile.hostID != nil || hosts.first?.isHere == true else { return nil }
        return resumeHost(here: here)
    }
}
