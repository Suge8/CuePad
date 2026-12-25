import CloudKit
import CueStore
import Testing

@testable import CueSync

struct OwnEchoTests {
  let fixture = try! Fixture()
  let cloud = EchoCloud()
  var store: CueStore { fixture.store }

  @Test func anUploadedVersionPulledBackAfterALaterEditIsNotAConflict() async throws {
    let (sync, card) = try await syncedCard()
    try await edit(card, "第一版")
    #expect(await sync.send(recordNames: [name(card)]))

    try await expectEchoIgnored(card, after: sync)
  }

  @Test func anUploadWhoseResultNeverArrivedIsNotAConflict() async throws {
    let (sync, card) = try await syncedCard()
    await cloud.loseResults()
    try await edit(card, "第一版")
    #expect(await !sync.send(recordNames: [name(card)]))

    try await expectEchoIgnored(card, after: sync)
  }

  private func syncedCard() async throws -> (CloudSync, Card) {
    let sync = CloudSync(store: store) { cloud }
    await sync.start()
    try await sync.syncNow()
    let card = try await store.createCard(body: "base")
    #expect(await sync.send(recordNames: [name(card)]))
    return (sync, card)
  }

  private func expectEchoIgnored(_ card: Card, after sync: CloudSync) async throws {
    await sync.stop()
    await cloud.hold()
    try await edit(card, "第二版")
    let restarted = CloudSync(store: store) { cloud }
    await restarted.start()
    try await restarted.syncNow()

    #expect(try await store.conflicts().isEmpty)
    #expect(try await store.card(card.id)?.body == "第二版")
    #expect(try await store.pendingSync().saves.map(\.id).contains(name(card)))
    await cloud.release()
    await restarted.stop()
  }

  private func edit(_ card: Card, _ body: String) async throws {
    await nextMillisecond()
    try await store.updateCard(card.id) { $0.body = body }
  }

  private func name(_ card: Card) -> String { card.id.uuidString.lowercased() }
}

actor EchoCloud: SimulatedCloudWrapper {
  let inner: SimulatedCloud
  private var holding = false
  private var held: [CheckedContinuation<Void, Never>] = []
  private var losesResults = false

  init() {
    let floor = CKRecord(recordType: PeerFloor.recordType, recordID: PeerFloor(zoneID: CloudSync.zoneID).id)
    floor[PeerFloor.field] = CueStore.peerFloor as NSNumber
    inner = SimulatedCloud([floor])
  }

  func hold() { holding = true }

  func release() {
    holding = false
    held.forEach { $0.resume() }
    held = []
  }

  func loseResults() { losesResults = true }

  func upload(saving: [CKRecord], deleting: [CKRecord.ID]) async throws -> SentRecords {
    if holding { await withCheckedContinuation { held.append($0) } }
    let sent = await inner.upload(saving: saving, deleting: deleting)
    if losesResults { throw CKError(.networkFailure) }
    return sent
  }
}
