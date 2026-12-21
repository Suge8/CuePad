import CloudKit
import CueStore
import CueSync
import Foundation

extension AppServices {
    /// `.iCloud` 不创建同步的两种情况：隔离模式（`CUEPAD_LIBRARY_DIR`，开发与验收用，不能碰真实账号的云端数据；
    /// 例外只有 Debug 构建的模拟云（`-CuePadSharedCloud`）与同步测量连开发环境（开发环境签名、`-CuePadCloudKit YES`），见 `DebugHooks.syncsIsolatedLibrary`）；
    /// 本机 ad-hoc 构建没有 iCloud 权限（CloudKit 缺权限时会直接抛 ObjC 异常使进程崩溃，只有签名构建才有）。
    static func makeSync(
        _ source: SyncSource, store: CueStore, location: LibraryLocation
    ) -> (engine: (any SyncControlling)?, status: SyncStatus) {
        switch source {
        case .custom(let sync): return (sync, .starting)
        case .built(let make, _): return (make(store), .starting)
        case .iCloud:
            guard let reason = iCloudOff(location) else { return (DebugHooks.cloudSync(store), .starting) }
            log.notice("同步未启用：\(reason, privacy: .public)")
            return (nil, .unavailable(reason))
        }
    }

    /// 这个进程连不连 iCloud（`makeSync` 的 `.iCloud`）；不连时交回原因。
    static func iCloudOff(_ location: LibraryLocation) -> String? {
        if location.isIsolated && !DebugHooks.syncsIsolatedLibrary { return String(localized: "开发用的隔离资料库，不连 iCloud") }
        if !Entitlements.hasCloudKit && !DebugHooks.sharedCloud { return String(localized: "这个构建没有 iCloud 权限（本机开发构建），不会同步") }
        return nil
    }

    /// 这个资料库位置会连 iCloud、而且账号登着：库打不开时，内容能从 iCloud 重新下载（`LibraryFailure.redownloadable`）。
    /// 模拟云（`-CuePadSharedCloud`）总当登着；认不出账号的当没登。
    static func iCloudSignedIn(_ location: LibraryLocation) async -> Bool {
        guard iCloudOff(location) == nil else { return false }
        if DebugHooks.sharedCloud { return true }
        return (try? await CKContainer(identifier: AppIdentity.iCloudContainer).accountStatus()) == .available
    }

    func startSync() {
        guard sync != nil else { return }
        syncing.startSync()
        followNetwork()
        #if os(macOS)
        startWakeSync()
        holdActivityWhilePolling()
        #endif
    }

    private func followNetwork() {
        let online = NetworkReturns.online()
        follow {
            for await online in online where online != self.online { self.online = online }
        }
    }

    func handleActivation() async {
        syncing.startPolling()
        relay?.resume()
        await sync?.activated()
        await syncing.syncNow()
    }

    var pollingCadence: SyncPoller.Cadence? {
        #if os(macOS)
        DebugHooks.syncBenchRemote
            ? .phone(hasOpenDeliveries: hasOpenDeliveries, isWatching: true, doorbell: doorbellFallback)
            : .mac(waiting: hasOpenDeliveries || !bridge.slots.isEmpty || cue.onDuty,
                   doorbell: relay.map { $0.isLive ? .live : $0.isDown ? .unreachable : .pending } ?? .pending, online: online)
        #else
        .phone(hasOpenDeliveries: hasOpenDeliveries, isWatching: !viewer.viewing.isEmpty, doorbell: doorbellFallback)
        #endif
    }

    func syncStatusChanged(to new: SyncStatus) {
        #if os(macOS)
        if new == .outdated { updates.checkInBackground() }
        #else
        switch new {
        case .noAccount: cueActivity?.invalidate(reason: "syncNoAccount")
        case .needsDecision: cueActivity?.invalidate(reason: "syncNeedsDecision")
        default: break
        }
        #endif
    }
}
