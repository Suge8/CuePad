import CueText
import Foundation

extension CueStore {
  /// 打不开的库挪到原目录里的 `cuepad-old-<日期时刻>/`（同名就加 -2、-3）：库文件连同 WAL、SHM，附件文件（缓存目录与库里的持久副本）一并挪进
  /// 它的 `Attachments/`，布局同一个库目录。下次打开在原处建新库，附件按需从 iCloud 重新取。
  /// 附件不能留在原处：新库刚建、还没追赶完时，启动时的回收（`removeStrayFiles`）把新库没引用的文件都删掉，旧库独有、没同步出去的附件就没了。
  /// 中途失败就把已挪的挪回去：WAL 留在原名下，新库会把旧库的日志当成自己的。交回挪去的目录。
  public static func setAside(_ location: LibraryLocation, at date: Date) throws -> URL {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd-HHmmss"
    let name = "cuepad-old-\(format.string(from: date))"
    let manager = FileManager.default
    let kept = sequence(first: 1) { $0 + 1 }.lazy
      .map { location.directory.appending(path: $0 == 1 ? name : "\(name)-\($0)", directoryHint: .isDirectory) }
      .first { !manager.fileExists(atPath: $0.path) }!
    let database = location.databaseURL
    let files = Self.files(of: location)
    let attachments = kept.appending(path: "Attachments", directoryHint: .isDirectory)
    let moves = ["-wal", "-shm", ""].map { (URL(filePath: database.path + $0), kept.appending(path: database.lastPathComponent + $0)) }
      + [files.directory, files.backups].flatMap { folder in
        AttachmentFiles.names(in: folder).filter(AttachmentKey.isValid).map { (folder.appending(path: $0), attachments.appending(path: $0)) }
      }
    var done: [(URL, URL)] = []
    do {
      try manager.createDirectory(at: attachments, withIntermediateDirectories: true)
      for (from, to) in moves where manager.fileExists(atPath: from.path) && !manager.fileExists(atPath: to.path) {
        try manager.moveItem(at: from, to: to)
        done.append((from, to))
      }
    } catch {
      for (from, to) in done.reversed() { try? manager.moveItem(at: to, to: from) }
      try? manager.removeItem(at: kept)
      throw error
    }
    return kept
  }
}
