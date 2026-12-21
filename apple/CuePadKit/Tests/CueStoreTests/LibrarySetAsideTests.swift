import CueStore
import Foundation
import Testing

/// 结构太旧打不开的库挪开（失败页的"从 iCloud 重新下载"）：库连同附件留在原目录里的一个文件夹，原处建新库。
@Suite struct LibrarySetAsideTests {
  let directory = TestLibraries.makeDirectory()
  var location: LibraryLocation { .isolated(directory) }
  let moment = Date(timeIntervalSince1970: 1_900_000_000)

  /// 一份用过的库：一张卡引用一个附件，库里有 WAL 与 SHM；然后标成比起点还旧的结构。交回附件键与它在库里的两处文件。
  /// 库在另一个目录里用 `CueStore` 建好、拷过来：App 只在打不开时才挪，那时没有实例开着它。建库的实例放掉最后一个引用后不当场释放
  /// （它自己提交的变更通知回到它的监听，处理时攥着它），在原处建就会开着被挪：SQLite 报 "vnode renamed while in use"，之后读这份库报 disk I/O error。
  private func oldLibrary(_ body: String) async throws -> (key: String, cached: URL, kept: URL) {
    let staging = TestLibraries.makeDirectory()
    let store = try CueStore(location: .isolated(staging))
    let key = try store.files.store(pngData(shade: .random(in: 0...1)))
    _ = try await store.createCard(body: "\(body) ![](cuepad://file/\(key))")
    try RawDB(LibraryLocation.isolated(staging).databaseURL).exec("VACUUM INTO '\(location.databaseURL.path)'")
    let built = try #require(store.files.fileURL(for: key))
    let cached = directory.appending(path: String(built.path.dropFirst(staging.path.count)))
    try FileManager.default.createDirectory(at: cached.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: built, to: cached)
    let backup = directory.appending(path: "Attachments/\(key)")
    try FileManager.default.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
    if !FileManager.default.fileExists(atPath: backup.path) { try FileManager.default.linkItem(at: cached, to: backup) }
    try RawDB(location.databaseURL).exec("PRAGMA user_version = \(CueStore.supportedSchemaVersions.lowerBound - 1)")
    for suffix in ["-wal", "-shm"] where !FileManager.default.fileExists(atPath: location.databaseURL.path + suffix) {
      FileManager.default.createFile(atPath: location.databaseURL.path + suffix, contents: nil)
    }
    return (key, cached, backup)
  }

  private func opensAsTooOld() -> Bool {
    do {
      _ = try CueStore(location: location)
      return false
    } catch CueStoreError.schemaTooOld {
      return true
    } catch {
      return false
    }
  }

  @Test func theOldLibraryAndItsAttachmentsMoveIntoAFolderAndANewLibraryStartsInPlace() async throws {
    let old = try await oldLibrary("离线时记的")
    #expect(opensAsTooOld())

    let kept = try CueStore.setAside(location, at: moment)

    #expect(kept.lastPathComponent.hasPrefix("cuepad-old-") && kept.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL)
    for name in ["cuepad.db", "cuepad.db-wal", "cuepad.db-shm"] {
      #expect(FileManager.default.fileExists(atPath: kept.appending(path: name).path), "\(name) 挪过去了")
      #expect(!FileManager.default.fileExists(atPath: directory.appending(path: name).path), "\(name) 不在原处")
    }
    let keptAttachment = kept.appending(path: "Attachments/\(old.key)")
    #expect(FileManager.default.fileExists(atPath: keptAttachment.path))
    #expect(try RawDB(kept.appending(path: "cuepad.db")).rows("SELECT body FROM cards WHERE body LIKE '离线时记的%'").count == 1)

    let second = try await oldLibrary("又一份旧库")
    let again = try CueStore.setAside(location, at: moment)
    #expect(again.lastPathComponent == kept.lastPathComponent + "-2")
    #expect(FileManager.default.fileExists(atPath: again.appending(path: "Attachments/\(second.key)").path))
    #expect(FileManager.default.fileExists(atPath: keptAttachment.path))

    let fresh = try CueStore(location: location)
    #expect(try await fresh.cards(in: Project.defaultID).isEmpty)
    _ = try await fresh.removeStrayFiles(drafts: [])
    #expect(FileManager.default.fileExists(atPath: keptAttachment.path), "新库的回收碰不到挪走的附件")
  }

  @Test func whenAMoveFailsHalfwayEverythingMovedGoesBackAndTheOldLibraryIsAsItWas() async throws {
    let old = try await oldLibrary("挪到一半失败")
    let caches = old.cached.deletingLastPathComponent()
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: caches.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path) }

    #expect(throws: (any Error).self) { try CueStore.setAside(location, at: moment) }

    let left = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix("cuepad-old-") }
    #expect(left.isEmpty)
    for name in ["cuepad.db", "cuepad.db-wal", "cuepad.db-shm"] {
      #expect(FileManager.default.fileExists(atPath: directory.appending(path: name).path), "\(name) 挪回来了")
    }
    #expect(FileManager.default.fileExists(atPath: old.cached.path) && FileManager.default.fileExists(atPath: old.kept.path))
    #expect(try RawDB(location.databaseURL).rows("SELECT body FROM cards WHERE body LIKE '挪到一半失败%'").count == 1)
    #expect(opensAsTooOld())
  }
}
