import CloudKit
import CueStore
import CueText
import Foundation
import Synchronization
import Testing

@testable import CueSync

@Suite struct RecordSenderTests {
  let rig = try! Rig()

  actor ScriptedServer: RecordUploader {
    private var script: [@Sendable ([CKRecord]) throws -> SentRecords]
    private(set) var uploads: [[String]] = []
    private(set) var deletions: [String] = []
    private(set) var preparations = 0

    init(_ script: [@Sendable ([CKRecord]) throws -> SentRecords]) { self.script = script }

    func upload(saving: [CKRecord], deleting: [CKRecord.ID]) async throws -> SentRecords {
      uploads.append(saving.map(\.recordID.recordName))
      deletions += deleting.map(\.recordName)
      if script.isEmpty { return SentRecords(saved: saving, deleted: deleting) }
      return try script.removeFirst()(saving)
    }

    func saveZone() async throws {}
    func prepared() { preparations += 1 }
  }

  @Test func aNeverSyncedDeviceThatFindsTheZoneMissingPreparesAgainAndUploads() async throws {
    let server = ScriptedServer([{ _ in throw CKError(.zoneNotFound) }])
    let sender = RecordSender(uploader: server, coordinator: rig.coordinator) { await server.prepared() }
    // 卡先写下再开始，头一批里就有它。先开始再写时，发送器可能抢先把库里自带的默认项目单独传一批、吃掉那次「区不在」，这张卡就只传一次
    let card = try await rig.store.createCard(body: "新装后第一条")
    await sender.start()
    await sender.flush()

    #expect(await server.preparations == 2)
    #expect(await server.uploads.filter { $0.contains(rig.id(card.id)) }.count == 2)
    #expect(try await !rig.reconcileDelta().saves.contains(rig.id(card.id)))
    await sender.stop()
  }

  @Test func aRecordTheServerRefusesDoesNotHoldBackLaterUploads() async throws {
    let bad = try await rig.store.createCard(body: "服务器不收这一版")
    let refused = rig.id(bad.id)
    let server = ScriptedServer([
      { records in
        SentRecords(
          saved: records.filter { $0.recordID.recordName != refused },
          failedSaves: records.filter { $0.recordID.recordName == refused }.map { ($0, CKError(.invalidArguments)) })
      }
    ])
    let sender = RecordSender(uploader: server, coordinator: rig.coordinator)
    await sender.start()
    await sender.flush()

    let said = try await rig.store.createCard(body: "之后说的话")
    #expect(await sender.send([rig.id(said.id)]))
    await sender.flush()
    #expect(await server.uploads.filter { $0.contains(refused) }.count == 1)
    await sender.stop()
  }

  @Test func deletingARecordWhoseEditWasRefusedStillReachesTheServer() async throws {
    let card = try await rig.store.createCard(body: "第一版")
    let server = ScriptedServer([
      { records in SentRecords(saved: records) },
      { records in SentRecords(failedSaves: records.map { ($0, CKError(.invalidArguments)) }) },
    ])
    let sender = RecordSender(uploader: server, coordinator: rig.coordinator)
    await sender.start()
    await sender.flush()

    await nextMillisecond()
    try await rig.store.updateCard(card.id) { $0.body = "服务器不收这一版" }
    await sender.flush()
    try await rig.store.purgeCard(card.id)
    await sender.flush()
    #expect(await server.deletions.contains(rig.id(card.id)))
    await sender.stop()
  }

  /// 对门槛的那个来回里，在传的一个传完了：补位手里的清单还列着它，不再传一遍。
  @Test func anAttachmentThatFinishesWhileTheNextIsBeingPreparedIsSentOnce() async throws {
    let server = HeldFiles(), coordinator = rig.coordinator, readies = Atomic(0)
    try await attach(1)
    let first = try #require(try await rig.store.pendingAttachments().first)
    let sender = FileSender(cloud: server, coordinator: coordinator, board: TransferBoard()) {
      guard readies.add(1, ordering: .relaxed).newValue == 2 else { return true }
      await server.release()
      try? await eventually("头一个传完") { await !coordinator.fileUploads.contains(first) }
      return true
    }
    await sender.start()
    try await eventually("头一个在传") { await server.uploads == [first] }
    try await attach(2)
    try await eventually("都传完") { try await rig.store.pendingAttachments().isEmpty }
    await sender.stop()
    #expect(await server.uploads.filter { $0 == first }.count == 1)
  }

  private func attach(_ size: Int) async throws {
    let key = try rig.store.files.store(pngData(width: size, height: size))
    _ = try await rig.store.createCard(body: CueFormat.imageMarkup(key: key))
  }

  /// 头一个上传停着，等 `release`。
  private actor HeldFiles: FileCloud, RecordUploader {
    private(set) var uploads: [String] = []
    private var gate: CheckedContinuation<Void, Never>?

    func release() { gate?.resume() }

    func uploadFile(_ record: CKRecord, progress: @escaping @Sendable (Double) -> Void) async throws -> SentRecords {
      uploads.append(record.recordID.recordName)
      if uploads.count == 1 { await withCheckedContinuation { gate = $0 } }
      return SentRecords(saved: [record.stamped()])
    }
    func resumedFileUploads() async throws -> [ResumedUpload] { [] }
    func downloadFile(_ id: CKRecord.ID, progress: @escaping @Sendable (Double) -> Void) async throws -> CKRecord? { nil }
    func upload(saving: [CKRecord], deleting: [CKRecord.ID]) async throws -> SentRecords { SentRecords(saved: saving, deleted: deleting) }
    func saveZone() async throws {}
  }

  @Test func aNewReplyIsUploadedRightAfterItIsWritten() async throws {
    let server = FakeUploader()
    let sender = RecordSender(uploader: server, coordinator: rig.coordinator)
    await sender.start()
    let recorder = StateRecorder(store: rig.store, hostID: "mac", timing: ManualTiming().timing)
    try await recorder.update(sessionID: "s1", state: .thinking, title: "修登录")
    let state = SessionState.recordID(sessionID: "s1").uuidString.lowercased()
    try await server.uploaded(state)
    try await recorder.update(sessionID: "s1", state: .tool, detail: "bash")
    await sender.flush()

    let reply = ChatMessage(sessionID: "s1", entryID: "a1", seq: 1, role: .pi, text: "改好了，测试全过", at: .now)
    try await rig.store.writeTranscript(SessionTranscript(sessionID: "s1", messages: [reply], recap: Recap(lastPrompt: "修登录", lastReply: "改好了，测试全过")))
    let message = try #require(try RawDB(rig.fixture.url).rows("SELECT id FROM piMessages").first?[0])
    try await server.waitUntil("答复与会话状态再次出现在上传里") { batches in
      batches.contains { $0.saves.contains(message) } && batches.filter { $0.saves.contains(state) }.count >= 2
    }
    await sender.stop()
  }
}
