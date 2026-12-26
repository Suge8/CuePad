#if os(macOS)
import CueBridge
import CueStore
import Foundation
import Observation

/// 一版更新：`build` 是构建号（Sparkle 比新旧用的、`CFBundleVersion`），`name` 是给人看的"版本（构建号）"，同 `AppServices.version`；
/// `notes` 是更新源里写的这一版改了什么（Markdown）。
nonisolated struct AppVersion: Equatable, Sendable {
    let build: String
    let name: String
    let notes: String?

    init(short: String, build: String, notes: String? = nil) {
        self.build = build
        self.notes = notes
        name = "\(short)（\(build)）"
    }
}

/// 更新器（Sparkle）报来的事。
protocol UpdaterEvents: AnyObject {
    func checking()
    /// 没有更新的。`phased`：照分批推送查的，还没轮到这台的没算
    func latest(phased: Bool)
    /// 有新版，要你点了才下
    func found(_ version: AppVersion)
    /// 在下这一版。`fraction` 只有点了装的那种有
    func downloading(_ version: AppVersion, fraction: Double?)
    /// 下完了，在解包、核签名
    func preparing(_ version: AppVersion)
    /// 下好了，等着装
    func ready(_ version: AppVersion)
    /// `installing`：没成的是点了装的那一趟
    func failed(_ reason: String, installing: Bool)
    /// 点了装、也下好了：返回 false 就先不重启，这版留着，之后再叫 `install`
    func relaunching(_ version: AppVersion) -> Bool
}

protocol AppUpdater: AnyObject {
    var events: UpdaterEvents? { get set }
    /// 定期查，有新版就在后台下好，退出时装
    var automatic: Bool { get set }
    /// 看一眼更新源。正式版按天分批推，`early` 不等轮到这台
    func check(early: Bool)
    /// 装上此刻最新的一版并重启，还没下好的先下
    func install()
}

/// 更新的状态只在这里：设置的"更新"与侧栏底下的更新钮都读它，两处的钮都是 `act`。
/// 开着自动更新时后台定期查，查到就下、下好是 `ready`，你点了当场装，不点就在退出时装；关了就停在 `available`，点了才下。
/// 装要重启 CuePad：托管的 Pi 脱离 App，新版经桥认回；靠管道连着 App 的 Claude Code、Codex 与 CuePad 拉起的 OpenCode 服务随 App 退出被收掉，
/// 所以还有撑不过重启的托管会话在干活或等你确认（`WorkState.hasPendingWork`，含等子代理）时是 `waiting`，等它们都空下来再自动装，等着时可以现在就装。
/// 等着时不占着更新器：后台照常查、照常换成更新的一版，空下来装的是那时最新的。
@Observable
final class UpdateService: UpdaterEvents {
    enum State: Equatable {
        /// 这次打开以来还没查过
        case idle
        case checking
        case latest
        case unreachable(String)
        case available(AppVersion)
        case downloading(AppVersion, fraction: Double?)
        case preparing(AppVersion)
        case failed(AppVersion, String, installing: Bool)
        case ready(AppVersion)
        case waiting(AppVersion, busy: Int)

        /// 比这一版新的那一版，没有就是 nil
        var version: AppVersion? {
            switch self {
            case .idle, .checking, .latest, .unreachable: nil
            case .available(let version), .downloading(let version, _), .preparing(let version), .failed(let version, _, _),
                 .ready(let version), .waiting(let version, _): version
            }
        }
    }

    private(set) var state = State.idle
    @ObservationIgnored private let updater: (any AppUpdater)?
    @ObservationIgnored private let bridge: Bridge
    @ObservationIgnored private let runtimes: [AgentKind: any AgentRuntime]
    @ObservationIgnored private let defaults: UserDefaults
    /// 点了"现在就装"：这一趟不等会话
    @ObservationIgnored private var hurried = false
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var nudges: Task<Void, Never>?
    static let checkNow = "\(AppIdentity.id).check-update"
    private static let installingKey = "updateInstalling"

    init(updater: (any AppUpdater)?, bridge: Bridge, runtimes: [AgentKind: any AgentRuntime], defaults: UserDefaults) {
        self.updater = updater
        self.bridge = bridge
        self.runtimes = runtimes
        self.defaults = defaults
        updater?.events = self
        guard updater != nil else { return }
        let asked = DarwinNotifications.notifications(named: Self.checkNow)
        nudges = Task { [weak self] in
            for await _ in asked { self?.check() }
        }
    }

    isolated deinit {
        nudges?.cancel()
    }

    var isAvailable: Bool { updater != nil }

    var automatic: Bool {
        get {
            access(keyPath: \.automatic)
            return updater?.automatic ?? false
        }
        set {
            withMutation(keyPath: \.automatic) { updater?.automatic = newValue }
        }
    }

    /// 上次退出前要装的那一版、这次已经是它了：取一次就清掉。装没成（还是旧版）也清掉，下次查会再报。
    func updatedTo() -> String? {
        guard let build = defaults.string(forKey: Self.installingKey) else { return nil }
        defaults.removeObject(forKey: Self.installingKey)
        return build == Bundle.main.infoDictionary?["CFBundleVersion"] as? String ? AppServices.version : nil
    }

    func check(early: Bool = false) { updater?.check(early: early) }

    /// 更新钮：此刻的下一步。没下成的照原来的路重来：后台下的只重下，点了装的接着装。
    func act() {
        switch state {
        case .idle, .latest, .unreachable, .failed(_, _, installing: false): check(early: true)
        case .available(let version), .ready(let version), .failed(let version, _, installing: true): install(version)
        case .waiting(let version, _): install(version, hurried: true)
        case .checking, .downloading, .preparing: break
        }
    }

    private func install(_ version: AppVersion, hurried: Bool = false) {
        watcher?.cancel()
        self.hurried = hurried
        state = .preparing(version)
        updater?.install()
    }

    private var busy: Int {
        bridge.sessions.count { $0.state.hasPendingWork && runtimes[$0.agent]?.hostedSessionsOutliveApp != true }
    }

    func checking() { if state.version == nil { state = .checking } }

    /// 照分批查说没有，推不翻已经知道的那版：多半只是还没轮到这台
    func latest(phased: Bool) { if !phased || state.version == nil { state = .latest } }

    func found(_ version: AppVersion) { reach(.available(version), version) }

    func downloading(_ version: AppVersion, fraction: Double?) { reach(.downloading(version, fraction: fraction), version) }

    func preparing(_ version: AppVersion) { reach(.preparing(version), version) }

    func ready(_ version: AppVersion) {
        defaults.set(version.build, forKey: Self.installingKey)
        reach(.ready(version), version)
    }

    /// 等会话空下来时后台走到哪一步都还是在等，只换成那一版
    private func reach(_ next: State, _ version: AppVersion) {
        state = if case .waiting(_, let busy) = state { .waiting(version, busy: busy) } else { next }
    }

    /// 没下成时 Sparkle 报两次，先是系统的原话、后是它笼统的一句，留前一次；手上已有新版时只是这一趟没看成，不碍事。
    func failed(_ reason: String, installing: Bool) {
        switch state {
        case .downloading(let version, _), .preparing(let version): state = .failed(version, reason, installing: installing)
        case .idle, .checking, .latest, .unreachable: state = .unreachable(reason)
        case .available, .failed, .ready, .waiting: break
        }
    }

    func relaunching(_ version: AppVersion) -> Bool {
        defaults.set(version.build, forKey: Self.installingKey)
        let busy = busy
        if busy == 0 || hurried { return true }
        state = .waiting(version, busy: busy)
        let changes = bridge.changes()
        watcher = Task { [weak self] in
            for await _ in changes {
                guard let self, case .waiting(let version, _) = state else { return }
                let busy = self.busy
                if busy == 0 { return install(version) }
                state = .waiting(version, busy: busy)
            }
        }
        return false
    }
}
#endif
