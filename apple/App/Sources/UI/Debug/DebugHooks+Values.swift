import CueStore
import SwiftUI
#if os(macOS)
import CueBridge
#endif

/// 产品代码读的调试启动参数（登记表 `DebugArgs` 只在 Debug 构建里）。Release 里每个都是写死的"没给"，正式包不带参数表、读它们的分支被编译器折掉；
/// 两边的成员一一对应，少写一边时 `xc.sh check` 的 Debug 或不带 DEBUG 的那次编译就报错。
extension DebugHooks {
    #if DEBUG
    static var quotaOpen: Bool { args.layoutOpts.quotaOpen }
    static var cuePanel: Bool { args.layoutOpts.cuePanel }
    static var toolsOpen: Bool { args.layoutOpts.toolsOpen }
    static var scheduleOpen: Bool { args.layoutOpts.scheduleOpen }
    static var modelMenu: Bool { args.layoutOpts.modelMenu }
    static var showsDone: Bool { args.layoutOpts.showsDone }
    static var stepOpen: String? { args.layoutOpts.stepOpen }
    static var mergePreview: Bool { args.layoutOpts.mergePreview }
    static var noticeHeld: Bool { args.layoutOpts.reader }
    static var settingScene: Bool { DebugScene.readyFile != nil && !DebugScene.isReady }
    static var settingsBottom: Bool { args.settingsBottom }
    static var crashSheet: Bool { args.crashSheet }
    static var eraseConfirming: Bool { args.erase == "confirm" }
    static var updateOpen: Bool { args.updateOpen }
    static var still: Bool { args.still }
    static var cueFocus: Bool { args.cueOpts.focus }
    static var cueFace: CueFace? {
        switch args.cueOpts.face {
        case "hold": .hold
        case "talk": .talk
        default: nil
        }
    }
    static var sky: SkyPeriod? { args.cueOpts.sky.flatMap(SkyPeriod.init(rawValue:)) }
    static var search: String { args.search ?? "" }
    static var taskFold: TaskFold { args.layoutOpts.tasksOpen ? TaskFold(showsAll: true, showsDone: true) : TaskFold() }
    static var spineOpen: Bool { args.spineOpen }
    static var selection: NSRange? {
        guard let parts = args.select?.split(separator: ":").compactMap({ Int($0) }), parts.count == 2 else { return nil }
        return NSRange(location: parts[0], length: parts[1])
    }

    static var offerSetup: Bool { args.offerSetup }
    static var followsExposure: Bool { args.exposure }
    static var liveActivity: Bool { args.liveActivity }
    static var notifications: Bool { args.notifications }
    static var demoMac: Bool { args.demoMac }
    static var alwaysReachable: Bool { (args.demoMac || args.driveOpts.cueFlow || args.cueOpts.presence == "sending") && args.sync == nil }
    static var sharedCloud: Bool { args.sharedCloud != nil }
    static var diagnosticsEvery: Duration? { args.diagnosticsEvery.map { .seconds($0) } }

    /// 隔离库（`CUEPAD_LIBRARY_DIR`）碰不碰真实世界：`-CuePadActsAs` 没给是不碰。
    static func isolatedTouchesRealWorld(releaseInstalled: @autoclosure () -> Bool) -> Bool {
        switch args.actsAs {
        case nil: false
        case .development?: !releaseInstalled()
        case .stranger?: true
        }
    }

    #if os(macOS)
    static var agentHome: URL? { args.agentHome }
    static var host: String? { args.host }
    static var cueBrain: URL? { args.driveOpts.cueBrain }
    static var syncBenchRemote: Bool { args.syncBench == "remote" }
    static var voiceCodex: URL? { args.voiceOpts.codex }

    /// `-CuePadVoiceToken <文件>`：隔离目录里的 Codex 没登录，通话的凭据从这份文件读。
    static func voiceAccess() throws -> CodexAccess? {
        guard let file = args.voiceOpts.token else { return nil }
        guard let access = CodexAccess(token: try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw CodexAccessError.signedOut
        }
        return access
    }
    #endif

    #else
    static var quotaOpen: Bool { false }
    static var cuePanel: Bool { false }
    static var toolsOpen: Bool { false }
    static var scheduleOpen: Bool { false }
    static var modelMenu: Bool { false }
    static var showsDone: Bool { false }
    static var stepOpen: String? { nil }
    static var mergePreview: Bool { false }
    static var noticeHeld: Bool { false }
    static var settingScene: Bool { false }
    static var settingsBottom: Bool { false }
    static var crashSheet: Bool { false }
    static var eraseConfirming: Bool { false }
    static var updateOpen: Bool { false }
    static var still: Bool { false }
    static var cueFocus: Bool { false }
    static var cueFace: CueFace? { nil }
    static var sky: SkyPeriod? { nil }
    static var search: String { "" }
    static var taskFold: TaskFold { TaskFold() }
    static var spineOpen: Bool { false }
    static var selection: NSRange? { nil }

    static var offerSetup: Bool { false }
    static var followsExposure: Bool { false }
    static var liveActivity: Bool { false }
    static var notifications: Bool { false }
    static var demoMac: Bool { false }
    static var alwaysReachable: Bool { false }
    static var sharedCloud: Bool { false }
    static var diagnosticsEvery: Duration? { nil }
    static func isolatedTouchesRealWorld(releaseInstalled: @autoclosure () -> Bool) -> Bool { false }

    #if os(macOS)
    static var agentHome: URL? { nil }
    static var host: String? { nil }
    static var cueBrain: URL? { nil }
    static var syncBenchRemote: Bool { false }
    static var voiceCodex: URL? { nil }
    static func voiceAccess() throws -> CodexAccess? { nil }
    #endif
    #endif

    // 只在 iOS 的声明只写一份、里面分两边：合并前不带 DEBUG 的那次编译只编 Mac，分成两份写时这里少一边没人拦
    #if os(iOS)
    static var searchListsSessions: Bool {
        #if DEBUG
        return args.searchScope == "sessions" || DebugScene.scene.map(["sessions", "cuerows"].contains) == true
        #else
        return false
        #endif
    }

    static var pinnedAlerts: AlertStatus? {
        #if DEBUG
        switch args.alertStatus {
        case "on": return AlertStatus(authorization: .authorized, registration: .registered, subscription: .active, cue: CueProfile.defaultName)
        case "pending": return AlertStatus(authorization: .authorized, registration: .pending, subscription: .off, cue: CueProfile.defaultName)
        case "denied": return AlertStatus(authorization: .denied, registration: .pending, subscription: .off, cue: CueProfile.defaultName)
        case "undetermined": return AlertStatus(authorization: .notDetermined, registration: .pending, subscription: .off, cue: CueProfile.defaultName)
        case "registerFailed": return AlertStatus(authorization: .authorized, registration: .failed(String(localized: "没有连接到 Apple 推送服务", table: "Demo")), subscription: .off, cue: CueProfile.defaultName)
        case "subscribeFailed": return AlertStatus(authorization: .authorized, registration: .registered, subscription: .failed(String(localized: "iCloud 账号不可用", table: "Demo")), cue: CueProfile.defaultName)
        default: return nil
        }
        #else
        return nil
        #endif
    }
    #endif
}
