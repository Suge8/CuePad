import CueStore
import CueSync
import SwiftUI

nonisolated struct SyncSummary: Equatable {
    let title: String
    let detail: String?
    let icon: Icon
    let tone: StatusTone

    var line: String { detail.map { String(localized: "\(title)：\($0)") } ?? title }

    /// 同步不通时写下、还没发出的话底下那一句
    var held: String { String(localized: "\(title)：这句先留在这里，连上后自动发出") }

    init(_ status: SyncStatus) {
        switch status {
        case .starting: (title, detail, icon, tone) = (String(localized: "正在连接 iCloud…"), nil, .syncStarting, .calm)
        case .unavailable(let reason): (title, detail, icon, tone) = (String(localized: "没有在同步"), reason, .syncOff, .notice)
        case .idle: (title, detail, icon, tone) = (String(localized: "已同步"), nil, .synced, .calm)
        case .offline: (title, detail, icon, tone) = (String(localized: "连不上 iCloud"), String(localized: "没有网络或 iCloud 暂时不通；本机改动都在，连上后自动上传"), .syncOff, .notice)
        case .noAccount:
            (title, detail, icon, tone) = (String(localized: "iCloud 没有开启"), Self.turnOnICloud, .syncOff, .notice)
        case .accountRestricted:
            (title, detail, icon, tone) = (String(localized: "iCloud 账号受限"), String(localized: "家长控制或设备管理限制了 iCloud，本机数据照常可用"), .syncRestricted, .notice)
        case .accountUnavailable, .accountUnconfirmed:
            (title, detail, icon, tone) = (String(localized: "iCloud 暂时不可用"), String(localized: "稍后会自动重试"), .syncTrouble, .notice)
        case .quotaExceeded:
            (title, detail, icon, tone) = (String(localized: "iCloud 空间不足"), String(localized: "本机改动都已保留，空间释放后自动上传"), .syncTrouble, .notice)
        case .needsDecision(let decision):
            (title, detail, icon, tone) = (String(localized: "同步已暂停，需要你决定"), Self.describe(decision), .syncPaused, .notice)
        case .outdated: (title, detail, icon, tone) = (String(localized: "这台的 CuePad 要更新"), Self.updateToSync, .syncPaused, .notice)
        case .failed: (title, detail, icon, tone) = (String(localized: "同步出错"), Self.failedDetail, .failure, .failure)
        }
    }

    private init(title: String, detail: String?, icon: Icon, tone: StatusTone) {
        (self.title, self.detail, self.icon, self.tone) = (title, detail, icon, tone)
    }

    static let syncing = SyncSummary(title: String(localized: "正在同步…"), detail: nil, icon: .syncing, tone: .calm)

    static let failedDetail = String(localized: "有改动没能同步，本机的内容都在；每一条为什么、会不会自动重试，点「查看」")

    static let updateToSync = String(localized: "别的设备已用新版，这台更新后接着同步；这期间写下的都在，更新后自动发出")
    #if os(iOS)
    static let update = URL(string: "itms-beta://")!
    #endif

    #if os(macOS)
    static let settingsTitle = String(localized: "打开系统设置")
    static let settings = URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings")!
    #else
    static let settingsTitle = String(localized: "打开设置")
    static let settings = URL(string: UIApplication.openSettingsURLString)!
    #endif

    #if os(macOS)
    static let turnOnICloud = String(localized: "在「系统设置 › Apple 账户 › iCloud」里登录，并在使用 iCloud 的 App 里打开 CuePad；打开后自动开始同步，本机数据不受影响")
    #else
    static let turnOnICloud = String(localized: "在「设置 › 你的名字 › iCloud › 使用 iCloud 的 App」里打开 CuePad（没登录 iCloud 时先登录）；打开后自动开始同步，本机数据不受影响")
    #endif

    private static func describe(_ decision: SyncDecision) -> String {
        switch decision {
        case .accountSwitched: String(localized: "iCloud 账号换了，本机数据属于上一个账号")
        case .cloudDataDeleted: String(localized: "iCloud 里的 CuePad 数据在 iCloud 设置里被删除了；这台的都还在，先不同步")
        case .cloudDataReset: String(localized: "有设备删除了全部数据，iCloud 里已清空；这台的都还在，先不同步")
        }
    }
}

extension SyncIssue {
    var text: String {
        switch problem {
        case .refused where kind == .request: String(localized: "iCloud 没接受这次同步，会自动重试")
        case .refused: String(localized: "\(subject)没被 iCloud 收下，会自动重试")
        case .local where kind == .incoming: String(localized: "\(subject)没能存进这台设备，下次同步会再试")
        case .local: String(localized: "这台设备的资料库读写出错，会自动重试")
        case .fileMissing: String(localized: "\(subject)的文件不在这台设备上，传不上去；下次打开 CuePad 会再试，还不行就重新添加它")
        case .unknownType: String(localized: "收到一条更新版本的 CuePad 写的内容，这版认不出，已跳过；更新这台后会补上")
        case .damaged: String(localized: "收到一张损坏的图片，已跳过")
        }
    }

    private var subject: String {
        switch recordType.flatMap(Table.init(rawValue:)) {
        case .cards: String(localized: "一张灵感或任务")
        case .projects: String(localized: "一个项目")
        case .sendRecords: String(localized: "一条发送记录")
        case .attachments: String(localized: "一张图片")
        case .piSessionStates, .piMessages: String(localized: "Agent 会话的内容")
        case .deliveryRequests: String(localized: "一条发给 Mac 的请求")
        case .directoryBindings: String(localized: "项目的文件夹")
        case .agentCatalogs: String(localized: "一个 Agent 的模型与命令")
        case .previews: String(localized: "Agent 发来的一份内容")
        case .accountQuotas: String(localized: "订阅额度")
        case .cueMessages: String(localized: "和 Cue 的一条对话")
        case .cueLines: String(localized: "Cue 记忆里的一条")
        case .cueProfile: String(localized: "Cue 的设置")
        case .cueState: String(localized: "Cue 此刻的状态")
        case .marks: String(localized: "看过与读到的位置")
        case .macPresence: String(localized: "一台 Mac 在不在线")
        case .macAgents: String(localized: "一台 Mac 上能用的 Agent 清单")
        case .sessionViewers: String(localized: "一台设备开着哪一页")
        case .activityDestinations: String(localized: "实时活动的推送地址")
        case .agentLibraries: String(localized: "一台 Mac 上的技能与规则")
        case .agentLibraryFiles: String(localized: "一台 Mac 上一份技能或规则的正文")
        case nil, .piSessions, .projectDirectories, .cueSummaries, .writeCounter, .syncRecords: String(localized: "一条记录")
        }
    }
}

/// 设置里那一行：发与收持续了一会儿（`syncLasting`）才写「正在同步…」，一闪而过的不写。
struct ShownSync: Equatable {
    let summary: SyncSummary
    let busy: Bool

    init(_ services: AppServices) {
        let syncing = services.syncing
        summary = syncing.syncLasting ? .syncing : SyncSummary(syncing.state.status)
        busy = syncing.isSyncingNow || syncing.state.status == .starting || syncing.syncLasting
    }
}
