import CloudKit
import CueStore
import Foundation
import Testing

@testable import CueSync

/// 叫来帮忙的那条（`SessionState.calledBy`）遇上不认得这一栏的旧版手机：它拉不到这一栏，把帮手当普通会话，对它说一句时替它建一件空任务。
@Suite struct CallSyncTests {
  let devices = try! HostAndPhone()

  @Test func 旧版手机对帮手说一句_看板上不多出一件_帮手仍归叫它的那条() async throws {
    let mac = devices.mac, phone = devices.phone, recorder = StateRecorder(store: mac.store, hostID: "mac")
    let project = try await mac.store.createProject(name: "Work", color: "blue").id
    try await mac.store.recordMacAgents(host: "mac", name: nil, [MacAgent(kind: .codex, model: nil, models: [])])
    let said = try await mac.store.requestDelivery("让 @Codex 看", to: SendTarget(kind: .piSession, name: "caller", ref: "caller"), on: "mac")
    try await recorder.update(
      sessionID: "caller", state: .thinking, title: "caller", projectID: project, turnOpener: TurnOpener(delivery: said.id, cue: false), hosted: true)
    let call = try await mac.store.call(.codex, saying: "看看", ticket: said.id)
    try await mac.store.seedLanded([said.id, call.id])
    try await recorder.update(
      sessionID: "helper", state: .settled, title: "helper", projectID: project, launchToken: call.launch?.token, hosted: true, agent: .codex)

    try await devices.push(mac)
    try await ZonePuller(source: BeforeCalls(cloud: devices.cloud), coordinator: phone.coordinator).pull()
    // 新版手机会按同步来的开会话请求补上（`claimLaunchedCards`），旧版没有这一列、也不补：抹掉它就是旧版手里的数据
    try RawDB(phone.fixture.url).exec("UPDATE piSessionStates SET calledBy = NULL")
    _ = try await phone.store.requestDelivery("讲讲你看到的", to: SendTarget(kind: .piSession, name: "helper", ref: "helper"), on: "mac")
    #expect(try await !devices.openTasks(of: "helper", on: phone).isEmpty, "旧版替它建了一件")
    try await devices.push(phone)
    try await devices.pull(mac)

    #expect(try await mac.store.sessionState("helper")?.calledBy == "caller")
    #expect(try await devices.openTasks(of: "helper", on: mac).isEmpty)
  }
}

private struct BeforeCalls: ZoneChangeSource {
  let cloud: SimulatedCloud

  func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch {
    var batch = try await cloud.changes(since: token, keys: keys.filter { $0 != "calledBy" })
    batch.modifications = batch.modifications.map(Self.old)
    return batch
  }

  func records(_ ids: [CKRecord.ID], keys: [String]) async throws -> [CKRecord] { try await cloud.records(ids, keys: keys).map(Self.old) }
  func records(of type: String, after cursor: Data?) async throws -> RecordPage { try await cloud.records(of: type, after: cursor) }

  private static func old(_ record: CKRecord) -> CKRecord {
    let copy = record.copy() as! CKRecord
    copy["calledBy"] = nil
    return copy
  }
}
