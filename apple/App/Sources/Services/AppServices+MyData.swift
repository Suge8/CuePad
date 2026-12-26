import CloudKit
import CueStore
import CueSync
import Foundation

/// 删除全部数据删得到哪。
enum EraseScope {
    /// 在同步、账号能用：连 iCloud 一起删。
    case withCloud
    /// 没登录 iCloud、账号受限、这个构建不连 iCloud：只有这台；iCloud 里若还有，要登录那个账号后在一台设备上再删一次。
    case notSyncing
    /// 换了 iCloud 账号、还没决定怎么接着：只有这台，之后换上现在这个账号的内容。那个账号 iCloud 里的不是这台的，不碰。
    case accountSwitched
}

/// 对整个资料库做的事，一次只做一件：导出要逐个读附件，这时删掉的话导出的那份缺着文件。
enum LibraryWork { case exporting, erasing, resolving }

struct LibraryBusy: LocalizedError {
    let work: LibraryWork
    var errorDescription: String? {
        switch work {
        case .exporting: String(localized: "正在导出全部内容，导完再试")
        case .erasing: String(localized: "正在删除数据，删完再试")
        case .resolving: String(localized: "正在处理 iCloud 同步，处理完再试")
        }
    }
}

/// 设置里"我的数据"的两件事：导出全部内容、删除全部数据。
extension AppServices {
    /// 导出、删除全部数据、定同步怎么接着（`resolveSync`）都从这里过；占着时第二件当场报 `LibraryBusy`，不排队等着删。
    func exclusively<T>(_ work: LibraryWork, _ body: () async throws -> T) async throws -> T {
        if let libraryWork { throw LibraryBusy(work: libraryWork) }
        libraryWork = work
        defer { libraryWork = nil }
        return try await body()
    }

    /// 在 `parent` 里新建一个文件夹写进全部内容（写法在 `LibraryExport`）；附件不在本机的从 iCloud 取。
    /// `finish` 是写完之后、占用放开之前还要做的（手机上打成 zip）。
    func exportLibrary<T>(into parent: URL, finish: (LibraryExport.Outcome) async throws -> T = { $0 }) async throws -> T {
        try await exclusively(.exporting) {
            let contents = try await store.libraryExport()
            let (files, sync) = (store.files, sync)
            return try await finish(try await contents.write(into: parent, at: .now) { key in
                if let local = files.fileURL(for: key) { return local }
                // 记录没到的算缺失：那台传不上来（空间满、离线）就一直不来，等着的话导出与删除都卡住
                return try await sync.fetchFile(key, awaitsRecord: false)
            })
        }
    }

    /// 此刻删除全部数据删得到哪。
    var eraseScope: EraseScope {
        guard sync != nil else { return .notSyncing }
        return switch syncing.state.status {
        case .noAccount, .accountRestricted, .unavailable: .notSyncing
        case .needsDecision(.accountSwitched): .accountSwitched
        default: .withCloud
        }
    }

    /// 删除全部数据：`scope` 是你确认时看到的那一种，照它删。iCloud 里 CuePad 的全部记录（`CloudSync.eraseEverything`，云端没删成就什么都不动），这台设备上的资料库、附件、回复框里的草稿
    /// 与诊断日志；Mac 上另有别的设备送来的诊断日志。设置（外观、快捷键、开关）不算数据，留着。
    func eraseAllData(_ scope: EraseScope) async throws {
        try await exclusively(.erasing) { try await erase(scope) }
    }

    private func erase(_ scope: EraseScope) async throws {
        #if os(iOS)
        await cueActivity?.invalidate(reason: "eraseAllData").value
        #endif
        switch scope {
        case .withCloud:
            // 别的设备当场来拉、停下问你；没删完的也按：可能已经删了一部分
            defer { relay?.ring() }
            try await sync?.eraseEverything()
        case .notSyncing: try await store.eraseContents()
        case .accountSwitched: try await settle(.eraseLocal)
        }
        settings.forgetDrafts()
        do { try eraseLogs() } catch { throw EraseInterrupted(reached: .library, underlying: error) }
    }

    private func eraseLogs() throws {
        try diagnostics.erase()
        #if os(macOS)
        do { try FileManager.default.removeItem(at: deviceLogs) } catch CocoaError.fileNoSuchFile {}
        #endif
    }

    /// 没删完时说删到了哪、接下来做什么。
    static func eraseFailure(_ error: any Error) -> String {
        guard let cut = error as? EraseInterrupted else { return String(localized: "没删成：\(error.localizedDescription)。再试一次") }
        let why = cut.underlying.localizedDescription
        return switch (cut.reached, cut.cause) {
        case (.nothing, .unreachable): String(localized: "连不上 iCloud，这次什么都没删；联网后再试")
        case (.nothing, .account): String(localized: "iCloud 账号这会儿不可用，这次什么都没删；稍后再试")
        case (.nothing, .other): String(localized: "没删成：\(why)。再试一次")
        case (.cloudUnconfirmed, _): String(localized: "iCloud 没确认删完，那里的可能已经删了；这台的还没删。联网后再点一次「删除全部数据」，会接着删完")
        case (.cloud, _): String(localized: "iCloud 里的已经删了，这台的没删成：\(why)。再点一次「删除全部数据」，会接着删完")
        case (.library, _): String(localized: "灵感、任务和附件都删了，诊断日志没删掉：\(why)。再点一次「删除全部数据」")
        }
    }
}
