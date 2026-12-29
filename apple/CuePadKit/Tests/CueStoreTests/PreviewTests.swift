import CueStore
import Foundation
import Testing

@Suite struct PreviewTests {
  let fixture = try! Fixture()
  var store: CueStore { fixture.store }

  private func file(_ name: String, _ text: String) throws -> (url: URL, name: String) {
    let url = fixture.directory.appending(path: "src-\(UUID().uuidString)").appending(path: name)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
    return (url, name)
  }

  @Test func previewsGoWithTheirQuietSessionAndASharedFileStaysWhileUsed() async throws {
    let now = Date.now
    let longAgo = now.addingTimeInterval(-30 * 86_400)
    for id in ["quiet", "active"] {
      try await store.upsertSession(IndexedSession(id: id, path: "/s/\(id).jsonl", cwd: "/w", lastActivityAt: id == "quiet" ? longAgo : now.addingTimeInterval(9 * 86_400)), host: "mac")
    }
    let quietOnes = try await store.seedAnswer("quiet", showing: [file("s.txt", "shared"), file("o.txt", "only")], at: longAgo)
    try await store.seedAnswer("active", showing: [file("s.txt", "shared")], at: longAgo)

    try await store.pruneMessages(olderThan: 7 * 86_400, now: now.addingTimeInterval(8 * 86_400))

    let quiet = try await store.previews(of: "quiet"), active = try await store.previews(of: "active")
    #expect(quiet.isEmpty && active.count == 1)
    let cached = { (key: String) in FileManager.default.fileExists(atPath: store.files.directory.appending(path: key).path) }
    #expect(cached(quietOnes[0].key) && !cached(quietOnes[1].key))
    #expect(try RawDB(fixture.url).rows("SELECT hash FROM attachments") == [[quietOnes[0].hash]])
  }
}
