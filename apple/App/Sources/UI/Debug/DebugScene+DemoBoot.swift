#if DEBUG
import CueStore
import Foundation

extension DebugScene {
    nonisolated static let demoBoot = "demo-boot"
    nonisolated static let demoHosts = ["demo-mac", "demo-mini"]

    nonisolated static func boot(of host: String) -> String? { demoHosts.contains(host) ? demoBoot : SystemBoot.id }

    static func demoRecorder(_ store: CueStore, host: String = "demo-mac", minInterval: Duration = StateRecorder.detailInterval) -> StateRecorder {
        StateRecorder(store: store, hostID: host, minInterval: minInterval, bootID: boot(of: host))
    }

    private static var presenceKeeper: Task<Void, Never>?
    private static var asleep = args.cueOpts.presence == "asleep"

    static func keepDemoPresence(_ store: CueStore) async throws {
        try await refreshDemoPresence(store)
        guard presenceKeeper == nil else { return }
        if let nap = args.cueOpts.wakes {
            Task { await running("演示 Mac 醒来") {
                try await Task.sleep(for: .seconds(nap))
                asleep = false
                try await refreshDemoPresence(store)
            } }
        }
        presenceKeeper = Task {
            while await Task.wait(for: MacPresence.renewal) {
                await running("续演示 Mac 的在线记录") { try await refreshDemoPresence(store) }
            }
        }
    }

    /// 演示会话的宿主是演示用的 Mac，不是这台：替它们各照宿主启动时判一次（补任务、收空任务、请随任务休眠，`launchMac`），
    /// 看板与侧栏上才有宿主补的那几件，同手机读到的宿主写下的样子。`launchMac` 顺带把它记成在线，之后按 `-CuePadPresence` 记回去。
    static func settleDemoHosts(_ services: AppServices) async throws {
        for host in demoHosts { _ = try CueStore(location: services.location, host: host).launchMac(host: host, bootID: demoBoot) { _ in true } }
        try await refreshDemoPresence(services.store)
    }

    private static func refreshDemoPresence(_ store: CueStore) async throws {
        for host in demoHosts {
            let awake = !(asleep && host == "demo-mac")
            try await store.recordMacPresence(host: host, bootID: demoBoot) { awake }
        }
    }
}

extension CueStore {
    func setDemoCueState(
        _ state: WorkState, detail: String? = nil, step: CueActivity.Touch? = nil, round: UUID? = nil, context: CueContext? = nil
    ) throws {
        let host = try cueProfile()?.hostID
        try setCueState(state, detail: detail, step: step, round: round, context: context, hostID: host, bootID: host.flatMap(DebugScene.boot(of:)))
    }
}
#endif
