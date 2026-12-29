import Foundation

/// 手机与 iPad 上缓存（附件、画好的缩略图与网页首屏）有上限，超了从最久没用的删起。删的都能再来：原件从 iCloud 取，
/// 没传完的在 `backups`、这次运行存下还没登记的在它的持有目录，`fileURL` 会从那两处接回来。所以这里能按文件时刻排先后。
extension AttachmentFiles {
  /// 要用这份文件：在本机就给出来，记下刚用过。
  @concurrent public func used(_ key: String) async -> URL? {
    guard let url = fileURL(for: key) else { return nil }
    try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: url.path)
    return url
  }

  @concurrent package func trim(to limit: Int) async throws {
    let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
    let folders = Self.names(in: caches).filter { $0.hasPrefix("CuePad") }.map { caches.appending(path: $0, directoryHint: .isDirectory) }
    let cached = try folders.flatMap { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: Array(keys)) }
      .compactMap { url -> (url: URL, bytes: Int, used: Date)? in
        guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
        return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
      }
    var total = cached.reduce(0) { $0 + $1.bytes }
    guard total > limit else { return }
    for file in cached.sorted(by: { $0.used < $1.used }) where total > limit {
      try Self.removeIfPresent(file.url)
      total -= file.bytes
    }
  }
}
