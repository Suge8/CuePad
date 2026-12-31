import CueStore
import CueSync
import SwiftUI

nonisolated struct SyncSummary: Equatable {
    let title: String
    let detail: String?
    let icon: Icon
    let tone: StatusTone

    /// 同步不通时写下、还没发出的话怎么了
    var held: String { String(localized: "\(title)：消息已保留，连接后自动发送") }

    init(_ status: SyncStatus) {
        switch status {
        case .starting: (title, detail, icon, tone) = (String(localized: "正在连接 iCloud…"), nil, .syncStarting, .calm)
        case .unavailable(let reason): (title, detail, icon, tone) = (String(localized: "未在同步"), reason, .syncOff, .notice)
        case .idle: (title, detail, icon, tone) = (String(localized: "已同步"), nil, .synced, .calm)
        case .offline: (title, detail, icon, tone) = (String(localized: "无法连接 iCloud"), String(localized: "没有网络或 iCloud 不可用。本机改动已保留，连接后自动上传"), .syncOff, .notice)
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
        case .outdated: (title, detail, icon, tone) = (String(localized: "请更新 CuePad"), Self.updateToSync, .syncPaused, .notice)
        case .failed: (title, detail, icon, tone) = (String(localized: "同步出错"), Self.failedDetail, .failure, .failure)
        }
    }

    private init(title: String, detail: String?, icon: Icon, tone: StatusTone) {
        (self.title, self.detail, self.icon, self.tone) = (title, detail, icon, tone)
    }

    static let syncing = SyncSummary(title: String(localized: "正在同步…"), detail: nil, icon: .syncing, tone: .calm)

    static let failedDetail = String(localized: "有改动未同步，本机内容都在。点「查看」了解原因")

    static let updateToSync = String(localized: "其他设备已更新。更新后恢复同步，期间的改动会保留")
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
    static let turnOnICloud = String(localized: "在「系统设置 › Apple 账户 › iCloud」里登录，并在使用 iCloud 的 App 里打开 CuePad，之后会自动同步")
    #else
    static let turnOnICloud = String(localized: "在「设置 › 你的名字 › iCloud › 使用 iCloud 的 App」里打开 CuePad，之后会自动同步；没有登录时请先登录")
    #endif

    private static func describe(_ decision: SyncDecision) -> String {
        switch decision {
        case .accountSwitched: String(localized: "iCloud 账号已更换，本机数据属于上一个账号")
        case .cloudDataDeleted: String(localized: "CuePad 的 iCloud 数据已在系统设置里删除。本机数据还在")
        case .cloudDataReset: String(localized: "有设备删除了全部数据，iCloud 已清空。本机数据还在")
        }
    }
}

nonisolated extension SyncStatus {
    /// 他不去弄就一直不通；别的自己会好
    var needsYou: Bool {
        switch self {
        case .noAccount, .accountRestricted, .quotaExceeded, .needsDecision, .outdated: true
        case .starting, .idle, .offline, .accountUnavailable, .accountUnconfirmed, .failed, .unavailable: false
        }
    }
}

extension SyncIssue {
    var text: String {
        switch problem {
        case .refused where kind == .request: String(localized: "iCloud 拒绝了这次同步，会自动重试")
        case .refused: String(localized: "\(subject)上传失败，会自动重试")
        case .local where kind == .incoming: String(localized: "\(subject)保存到本机失败，下次同步时重试")
        case .local: String(localized: "这台设备的资料库读写出错，会自动重试")
        case .fileMissing: String(localized: "\(subject)的文件不在本机，无法上传；下次打开时重试，仍失败请重新添加")
        case .unknownType: String(localized: "已跳过一条由新版 CuePad 写入的内容，更新这台设备后会补上")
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
        case .previews: String(localized: "一份作品")
        case .thumbs: String(localized: "一张预览图")
        case .folderCopies: String(localized: "一个项目文件夹里的内容")
        case .tokenDays: String(localized: "一天的 token 用量")
        case .accountQuotas: String(localized: "订阅额度")
        case .cueMessages: String(localized: "和 Cue 的一条对话")
        case .cueLines: String(localized: "Cue 记忆里的一条")
        case .cueProfile: String(localized: "Cue 的设置")
        case .cueState: String(localized: "Cue 的当前状态")
        case .marks: String(localized: "阅读进度")
        case .macPresence: String(localized: "一台 Mac 的在线状态")
        case .macAgents: String(localized: "一台 Mac 的 Agent 列表")
        case .sessionViewers: String(localized: "一台设备打开的页面")
        case .activityDestinations: String(localized: "实时活动的推送地址")
        case .agentLibraries: String(localized: "一台 Mac 上的技能与规则")
        case .agentLibraryFiles: String(localized: "一台 Mac 上一份技能或规则的正文")
        case nil, .piSessions, .projectDirectories, .writeCounter, .syncRecords: String(localized: "一条记录")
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
