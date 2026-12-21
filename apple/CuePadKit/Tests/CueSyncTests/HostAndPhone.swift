import CueStore
import Foundation

@testable import CueSync

/// 一台宿主 Mac 与一台手机共用一朵模拟云（`SimulatedCloud`：版本标签、删除墓碑照服务器的样子），按实时与后台两条通道分开推拉。
struct HostAndPhone {
  let mac: Rig
  let phone: Rig
  let cloud = SimulatedCloud()

  init() throws {
    mac = try Rig(host: "mac")
    phone = try Rig(host: nil)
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

  func openTasks(of session: String, on rig: Rig) async throws -> [Card] {
    try await rig.store.tasks(.todo, .inProgress).flatMap(\.tasks).filter { $0.piSessionID == session }
  }
}
