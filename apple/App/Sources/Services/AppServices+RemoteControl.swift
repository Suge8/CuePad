#if os(macOS)
import CueStore
import Foundation

/// 设置里"允许手机遥控这台 Mac"（默认开）。遥控只有这几条路，开关都在入口处生效（`RemoteControl`）：
/// - iCloud 里别的设备写来的投送请求（开会话、发话、批准、斜杠命令、绑文件夹、改技能与规则）：执行器认出来处就回绝（`MacExecutor.run`）；
/// - 别的设备对 Cue 说的话：不交给 Cue，Cue 会替你开会话（`CueStore.cueMessagesToDeliver`）；
/// - 中转上别的设备发来的通话与活预览信令：丢掉，活预览的端口只在信令里要了才开，也就不开（`startRelay`）。
/// 门铃（中转上的 ring）只叫这台去拉一次 iCloud，不带要执行的东西，照常响：关了遥控，同步照常。
extension AppServices {
    func setRemoteControl(_ allowed: Bool) {
        settings.remoteControl = allowed
        store.remote.allow(allowed)
        publishRemoteControl()
        // 断开中转重连：正连着的通话与活预览随之结束，之后到的信令在入口处被丢掉
        if !allowed, let relay { Task { await relay.reconnect() } }
    }

    /// 告诉别的设备这台开没开：启动时与改了开关时。
    func publishRemoteControl() {
        let (store, host, allowed) = (store, hostID, settings.remoteControl)
        Task {
            do { try await store.publishRemote(host: host, allowed: allowed) } catch {
                reportIssue(StartupIssue(String(localized: "手机与 iPad 可能不知道这台 Mac 的手机遥控开没开"), error))
            }
        }
    }
}
#endif
