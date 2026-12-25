import CueStore
import CueSync
import Foundation
#if os(macOS)
import AppKit
#endif

extension DebugHooks {
    static func observed(_ value: some Sendable) {
        #if DEBUG && os(macOS)
        if SyncBench.role != nil { SyncBench.Watch.observed(value) }
        #endif
    }

    /// 不连门铃（`-CuePadSyncBenchNoRelay YES`）：量门铃不通时只靠按节奏拉的那条路，不停正式中转。
    static var relayOff: Bool {
        #if DEBUG && os(macOS)
        SyncBench.relayOff
        #else
        false
        #endif
    }

    /// 连 iCloud 的同步：给了 `-CuePadSharedCloud` 的实例换成 `CloudOutage` 里连模拟云的那份，测量实例没给时连 CloudKit 开发环境，其余就是 `CloudSync(store:)`。
    static func cloudSync(_ store: CueStore) -> CloudSync {
        #if DEBUG
        if let shared = args.sharedCloud {
            if let seconds = args.networkDown { cutNetwork(for: .seconds(seconds)) }
            if let file = args.networkFile { followNetworkFile(file) }
            return CloudOutage.cloudSync(store: store, shared: shared, budget: nil)
        }
        #endif
        #if DEBUG && os(macOS)
        if SyncBench.role != nil { return CloudOutage.cloudSync(store: store, shared: nil, budget: SyncBench.budget) }
        #endif
        return CloudSync(store: store)
    }

    #if DEBUG
    private static func cutNetwork(for duration: Duration) {
        CloudOutage.set(true, path: true)
        Task {
            try? await Task.sleep(for: duration)
            CloudOutage.set(false, path: true)
        }
    }

    private static func followNetworkFile(_ file: URL) {
        Task {
            var done = ""
            while !Task.isCancelled {
                if let line = try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), line != done {
                    done = line
                    obeyNetwork(String(line.split(separator: " ").last ?? ""))
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private static func obeyNetwork(_ word: String) {
        switch word {
        case "down": CloudOutage.set(true, path: true)
        case "up": CloudOutage.set(false, path: true)
        case "unreachable": CloudOutage.set(true)
        case "reachable": CloudOutage.set(false)
        case "switch": CloudOutage.switchPath()
        #if os(macOS)
        case "sleep": NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: NSWorkspace.shared)
        case "wake": NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
        #endif
        default: fatalError("-CuePadNetworkFile 不认识 \(word)")
        }
    }
    #endif
}
