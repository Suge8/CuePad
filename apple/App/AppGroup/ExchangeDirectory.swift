import CueStore
import Foundation

/// App 与扩展交换的文件放哪：小组件读的快照、分享扩展放进来的内容（读不出的挪到旁边，`CaptureQueue`）。
/// iOS 上扩展进不了 App 自己的容器，所以在 App Group 容器里；这里只放整份替换的文件，不放要上锁的（`LibraryLocation`）。
/// 隔离库与 Mac（没有扩展）在库目录里。
nonisolated struct ExchangeDirectory: Sendable {
    let url: URL

    var snapshots: URL { url.appending(path: "Snapshots", directoryHint: .isDirectory) }
    var capture: URL { url.appending(path: "Capture", directoryHint: .isDirectory) }

    #if os(iOS)
    static func shared() throws -> ExchangeDirectory {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppIdentity.appGroup) else {
            throw Unavailable(group: AppIdentity.appGroup)
        }
        return ExchangeDirectory(url: container.appending(path: "Library", directoryHint: .isDirectory))
    }

    private struct Unavailable: LocalizedError {
        let group: String
        var errorDescription: String? { String(localized: "无法访问共享容器 \(group)：App 没有该 App Group 的权限（真机需要开发者签名）") }
    }
    #endif
}

extension LibraryLocation {
    func exchange() throws -> ExchangeDirectory {
        #if os(iOS)
        if !isIsolated { return try .shared() }
        #endif
        return ExchangeDirectory(url: directory)
    }
}
