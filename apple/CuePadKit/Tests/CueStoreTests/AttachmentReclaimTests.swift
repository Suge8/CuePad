import CueStore
import Foundation
import Testing

@Suite struct AttachmentReclaimTests {
  let fixture = try! Fixture()
  var store: CueStore { fixture.store }
  var cached: URL { fixture.directory.appending(path: "Caches/CuePadAttachments", directoryHint: .isDirectory) }

  private func ref(_ key: String) -> String { "text ![](cuepad://file/\(key)) more" }

  private func exists(_ key: String) throws -> Bool {
    let row = try RawDB(fixture.url).rows("SELECT 1 FROM attachments WHERE hash || '.' || format = '\(key)'")
    let file = FileManager.default.fileExists(atPath: cached.appending(path: key).path)
    #expect(row.isEmpty || file, "附件记录必须有文件")
    return file
  }

  @Test func purgingACardDropsOnlyImagesNothingElseStillUses() async throws {
    let images = try (0..<6).map { try store.files.store(pngData(width: 8, height: 8, shade: CGFloat($0) / 10)) }
    let (shared, inTrash, sent, inCue, solo, pending) = (images[0], images[1], images[2], images[3], images[4], images[5])
    let doomed = try await store.createCard(body: [shared, inTrash, sent, inCue, solo].map(ref).joined())
    _ = try await store.createCard(body: ref(shared))
    let trashed = try await store.createCard(body: ref(inTrash))
    try await store.trashCard(trashed.id)
    try await store.recordSend(ref(sent), to: SendTarget(kind: .piSession, name: "s", ref: "s1"), card: doomed.id)
    try await store.addCueMessage(.you, text: ref(inCue))

    try await store.purgeCard(doomed.id)

    for kept in [shared, inTrash, sent, inCue, pending] { #expect(try exists(kept)) }
    #expect(try !exists(solo))
    try await store.purgeCard(trashed.id)
    #expect(try !exists(inTrash))
  }

  /// 回收按各处原文认引用：引用不在图片写法里、后面紧跟标点或换行、两条紧挨着，工具结果与待定工具的 JSON 里旁边有转义的引号，
  /// 开会话请求存成 JSON 时斜杠被转义，这些都算还引着，不删。
  @Test func referencesInAnyStoredShapeKeepTheFile() async throws {
    let keys = try (0..<9).map { try store.files.store(pngData(width: 4, height: 4, shade: CGFloat($0) / 10)) }
    let solo = keys[8]
    let doomed = try await store.createCard(body: keys.map(ref).joined())
    _ = try await store.createCard(body: "见图cuepad://file/\(keys[0])。\n下一行")
    try await store.addCueMessage(.you, text: "[图](cuepad://file/\(keys[1]))\n")
    try await store.recordSend("`cuepad://file/\(keys[2]))`, 再看", to: SendTarget(kind: .piSession, name: "s", ref: "s1"), card: nil)
    let raw = try RawDB(fixture.url)
    try raw.exec("""
      INSERT INTO piMessages (id, sessionID, seq, role, text, at, tools, createdAt, modifiedAt) VALUES
        ('m1', 's1', 1, 'user', '（见 cuepad://file/\(keys[3]))）', 0, NULL, 0, 0),
        ('m2', 's1', 2, 'assistant', '', 0, '{"images":["\(keys[4])"],"out":"he said \\"ok\\"\\n"}', 0, 0)
      """)
    try raw.exec("""
      INSERT INTO piSessionStates (id, sessionID, hostID, title, state, stateSince, createdAt, modifiedAt, pendingTools) VALUES
        ('\(UUID().uuidString)', 's2', 'mac', 't', 'working', 0, 0, 0, '{"items":[{"kind":"read","images":["\(keys[5])"],"target":"a \\"q\\""}]}')
      """)
    _ = try await store.requestDelivery("看 ![](cuepad://file/\(keys[6]))", to: SendTarget(kind: .piSession, name: "pi", ref: "s"), on: "mac")
    _ = try await store.createCard(body: "cuepad://file/\(keys[7]))cuepad://file/\(keys[0]))")

    try await store.purgeCard(doomed.id)

    for kept in keys.dropLast() { #expect(try exists(kept), "\(keys.firstIndex(of: kept)!) 还引着") }
    #expect(try !exists(solo))
  }
}
