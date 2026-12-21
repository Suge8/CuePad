#if os(macOS)
import Foundation

/// 按节奏拉取（`pollingCadence` 不为 nil：门铃不通又有等的时候，或有网而中转连不上的时候）期间持有系统活动，不让 App Nap 节流这一拉。
///
/// 用户离开后 App Nap 把 App 放进后台节流档（只在能效核、最低优先级）：别的程序占满 CPU 时进程整段拿不到 CPU，按节奏的拉取能停几分钟
/// （正式版出现过 406 秒；只持有活动不另开只读连接，仍会饿几十秒，两样都要）。门铃不通时这一拉是别的设备写来的东西到达的唯一通路，
/// 所以这段时间接受不进 App Nap 的能耗；不阻止系统睡眠，没有在拉就放掉。
/// 门铃通着时不持有活动：中转空闲时自己发 ping、URLSession 自动回，本机心跳晚醒不让中转断开；整段拿不到 CPU 久到中转断开的，醒来重连、入房先拉一次。
/// 停摆由拉取器自己记（`SyncPoller` 的睡眠迟醒与一拉的用时，类别 stall），主线程卡住由 `MainThreadWatch` 看着。
extension AppServices {
    func holdActivityWhilePolling() {
        follow {
            var held: NSObjectProtocol?
            for await polling in Observations({ self.pollingCadence != nil }) where polling != (held != nil) {
                if let activity = held {
                    ProcessInfo.processInfo.endActivity(activity)
                    held = nil
                } else {
                    held = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "按节奏从 iCloud 拉取")
                }
            }
            if let held { ProcessInfo.processInfo.endActivity(held) }
        }
    }
}
#endif
