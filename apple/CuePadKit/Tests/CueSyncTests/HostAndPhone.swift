import CueStore
import Foundation

@testable import CueSync

/// 一台宿主 Mac 与一台手机共用一朵模拟云（`SimulatedCloud`：版本标签、删除墓碑照服务器的样子），按实时与后台两条通道分开推拉。
struct HostAndPhone {
  let mac: Rig
  let phone: Rig
  let cloud = SimulatedCloud()

  init(timing: Timing = .system) throws {
    mac = try Rig(timing: timing, host: "mac")
    phone = try Rig(timing: timing, host: nil)
  }

  func push(_ rig: Rig, _ lanes: [Lane] = Lane.allCases) async throws {
    for lane in lanes {
      let batch = try await rig.coordinator.nextBatch(lane, limit: .max)
      guard !batch.isEmpty else { continue }
      _ = await rig.coordinator.sent(await cloud.upload(saving: batch.saves, deleting: batch.deletes), for: batch)
    }
  }

  func pull(_ rig: Rig) async throws {
    try await ZonePuller(source: cloud, coordinator: rig.coordinator).pull()
  }

  func sync() async throws {
    for _ in 0..<3 {
      try await push(mac)
      try await pull(phone)
      try await push(phone)
      try await pull(mac)
    }
  }

  /// 宿主上一条干过活、有一件自己的空任务的会话，两边都已同步。
  func sessionWithItsTask(_ id: String = "s1", timing: ManualTiming) async throws -> UUID {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: timing.timing)
    try await recorder.update(sessionID: id, state: .thinking, title: "会话")
    try await recorder.update(sessionID: id, state: .settled)
    guard let empty = try await mac.store.sessionOwners([id])[id]?.task.id else { throw CueStoreError.notFound }
    try await sync()
    return empty
  }

  /// 宿主把一件有名任务挂到会话上，随即把那件空的收进回收站。
  func hostBindsNamedTask(_ id: String = "s1") async throws -> UUID {
    let named = try await mac.store.createTask("登录页白屏")
    try await mac.store.bindSession(id, to: named.id)
    return named.id
  }

  func openTasks(of session: String, on rig: Rig) async throws -> [Card] {
    try await rig.store.tasks(.todo, .inProgress).flatMap(\.tasks).filter { $0.piSessionID == session }
  }
}
