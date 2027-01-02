#if os(iOS)
import CueStore
import Foundation

/// 更新前手机的资料库在 App Group 容器的 `Library/` 里（为什么不能在那，见 `LibraryLocation`）：打开库之前搬过来一次，到期一起删：#1024。
/// 库文件最后搬，所以这边有了 `cuepad.db` 就是全搬完了；中途被结束，下次打开从剩下的接着搬。这边已有库、那边又出现一份的（装回旧版用过），用这边的，那边的不动。
/// 只搬点名的：那个目录里还有系统放 App Group 偏好的 `Preferences`、系统自己的缓存，和留在原处的交换文件（`ExchangeDirectory`）。
/// 只改名：撞上已有的、不在同一个卷就抛错，不覆盖、不拷贝。搬不成就不开库（`LibraryFailure`），不在新位置另建空库。
extension LibraryLocation {
    func moveOutOfAppGroup() throws {
        guard !isIsolated, !FileManager.default.fileExists(atPath: databaseURL.path) else { return }
        let old = try exchange().url, oldCaches = old.appending(path: "Caches", directoryHint: .isDirectory)
        let names = try Self.names(in: old)
        let cached = try Self.names(in: oldCaches).filter { $0.hasPrefix("CuePad") }
        let beside = names.filter { ["Attachments", "Diagnostics"].contains($0) || $0.hasPrefix("cuepad-old-") }
        let database = ["cuepad.db-wal", "cuepad.db-shm", "cuepad.db"].filter(names.contains)
        for (from, to, name) in cached.map({ (oldCaches, caches, $0) }) + (beside + database).map({ (old, directory, $0) }) {
            try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
            let source = from.appending(path: name).path
            guard renamex_np(source, to.appending(path: name).path, UInt32(RENAME_EXCL)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO, userInfo: [NSFilePathErrorKey: source])
            }
        }
    }

    private static func names(in folder: URL) throws -> [String] {
        do { return try FileManager.default.contentsOfDirectory(atPath: folder.path) } catch CocoaError.fileReadNoSuchFile { return [] }
    }
}
#endif
