#if os(iOS)
import CueStore
import Foundation
import os

/// 更新前手机的资料库在 App Group 容器的 `Library/` 里（为什么不能在那，见 `LibraryLocation`）：打开库之前搬过来一次，到期一起删：#1024。
/// 库文件最后搬，所以这边有了 `cuepad.db` 就是全搬完了；中途被结束，下次打开从剩下的接着搬。这边已有库、那边又出现一份的（装回旧版用过），用这边的，那边的不动。
/// 只搬点名的：那个目录里还有系统放 App Group 偏好的 `Preferences`、系统自己的缓存，和留在原处的交换文件（`ExchangeDirectory`）。
/// 只改名：撞上已有的、不在同一个卷就抛错，不覆盖、不拷贝。搬不成就不开库（`LibraryFailure`），不在新位置另建空库。
/// 缓存例外，丢了能重来：这边的同名缓存（2026 年 10 月有几版也把缓存放在这里，没人清）先删掉，出了别的错也只记日志、照常开库。
extension LibraryLocation {
    func moveOutOfAppGroup() throws {
        guard !isIsolated, !FileManager.default.fileExists(atPath: databaseURL.path) else { return }
        let old = try exchange().url, names = try Self.names(in: old)
        do { try moveCaches(from: old.appending(path: "Caches", directoryHint: .isDirectory)) } catch {
            Logger(subsystem: AppIdentity.id, category: "launch").error("缓存没搬过来，用到时重做：\(String(describing: error), privacy: .public)")
        }
        let beside = names.filter { ["Attachments", "Diagnostics"].contains($0) || $0.hasPrefix("cuepad-old-") }
        let database = ["cuepad.db-wal", "cuepad.db-shm", "cuepad.db"].filter(names.contains)
        for name in beside + database { try Self.move(name, from: old, to: directory) }
    }

    private func moveCaches(from old: URL) throws {
        for name in try Self.names(in: old) where name.hasPrefix("CuePad") {
            try? FileManager.default.removeItem(at: caches.appending(path: name))
            try Self.move(name, from: old, to: caches)
        }
    }

    private static func move(_ name: String, from: URL, to: URL) throws {
        try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        let source = from.appending(path: name).path
        guard renamex_np(source, to.appending(path: name).path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO, userInfo: [NSFilePathErrorKey: source])
        }
    }

    private static func names(in folder: URL) throws -> [String] {
        do { return try FileManager.default.contentsOfDirectory(atPath: folder.path) } catch CocoaError.fileReadNoSuchFile { return [] }
    }
}
#endif
