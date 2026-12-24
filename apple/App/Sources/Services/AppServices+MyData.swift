import CloudKit
import CueStore
import CueSync
import Foundation

/// 对整个资料库做的事，一次只做一件：导出要逐个读附件，这时删掉的话导出的那份缺着文件。
enum LibraryWork { case exporting, erasing }

struct LibraryBusy: LocalizedError {
    let work: LibraryWork
    var errorDescription: String? {
        switch work {
        case .exporting: String(localized: "正在导出全部内容，导完再试")
        case .erasing: String(localized: "正在删除数据，删完再试")
        }
    }
}

/// 设置里"我的数据"的两件事：导出全部内容、删除全部数据。
extension AppServices {
    /// 导出与两条删除的路（删除全部数据、同步时跟着清空这台）都从这里过；占着时第二件当场报 `LibraryBusy`，不排队等着删。
    func exclusively<T>(_ work: LibraryWork, _ body: () async throws -> T) async throws -> T {
        if let libraryWork { throw LibraryBusy(work: libraryWork) }
        libraryWork = work
        defer { libraryWork = nil }
        return try await body()
    }

    /// 在 `parent` 里新建一个文件夹写进全部内容（写法在 `LibraryExport`）；附件不在本机的从 iCloud 取。
    func exportLibrary(into parent: URL) async throws -> LibraryExport.Outcome {
        try await exclusively(.exporting) {
            let contents = try await store.libraryExport()
            let (store, files, sync) = (store, store.files, sync)
            return try await contents.write(into: parent, at: .now) { key in
                if let local = files.fileURL(for: key) { return local }
                // 取文件会一直等记录到；那台传不上来（空间满、离线）就等不到，导出与删除都卡住。记录没到的算缺失
                guard try await store.knowsAttachment(key) else { throw CueStoreError.notFound }
                return try await sync.fetchFile(key)
            }
        }
    }

    /// 删除全部数据删得到哪：在同步、账号能用时连 iCloud 一起删；没在同步（没登录 iCloud、账号受限、这个构建不连 iCloud）时只有这台，
    /// iCloud 里若还有，要登录那个账号后在一台设备上再删一次。
    var erasesCloud: Bool {
        guard sync != nil else { return false }
        switch syncing.state.status {
        case .noAccount, .accountRestricted, .unavailable: return false
        default: return true
        }
    }

    /// 删除全部数据：iCloud 里 CuePad 的全部记录（`CloudSync.eraseEverything`，云端没删成就什么都不动），这台设备上的资料库、附件、回复框里的草稿
    /// 与诊断日志；Mac 上另有别的设备送来的诊断日志。设置（外观、快捷键、开关）不算数据，留着。
    func eraseAllData() async throws {
        try await exclusively(.erasing) { try await erase() }
    }

    private func erase() async throws {
        #if os(iOS)
        await cueActivity?.invalidate(reason: "eraseAllData").value
        #endif
        if erasesCloud, let sync {
            try await sync.eraseEverything()
        } else {
            try await store.eraseContents()
        }
        settings.forgetDrafts()
        try diagnostics.erase()
        #if os(macOS)
        do { try FileManager.default.removeItem(at: deviceLogs) } catch CocoaError.fileNoSuchFile {}
        #endif
    }

    /// 没删成时说什么：云端先删、删成才动本机（`CloudSync.eraseEverything`），连不上与账号不可用时两边都原样。
    static func eraseFailure(_ error: any Error) -> String {
        if let busy = error as? LibraryBusy { return busy.localizedDescription }
        return switch (error as? CKError)?.code {
        case .networkUnavailable?, .networkFailure?, .serviceUnavailable?, .requestRateLimited?, .zoneBusy?:
            String(localized: "连不上 iCloud，什么都没删；联网后再试")
        case .notAuthenticated?:
            String(localized: "iCloud 账号这会儿不可用，什么都没删；稍后再试")
        default:
            String(localized: "没删成：\(error.localizedDescription)。再试一次")
        }
    }
}
