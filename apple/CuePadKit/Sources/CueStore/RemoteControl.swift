import Foundation
import Synchronization

/// 手机遥控（Mac 设置里的"允许手机遥控这台 Mac"）在资料库这一侧：
/// - 这台 Mac 开没开（`allowed`）由 App 按本机的设置给：设置只在本机、不同步，同一个 Apple ID 下别的设备改不了它。关着时，别的设备写来的投送请求
///   不执行（`refusesRemote`，开会话、发话、批准、斜杠命令、改技能都走投送请求），对 Cue 说的话不交给 Cue（`cueMessagesToDeliver`）。
///   来处记在本机列 `arrived`，经同步落库的那一刻记下（`markArrived`）：1 是别的设备写的，2 是关着时到的对 Cue 说的话，以后打开也不交（不让旧话迟到地执行）。
/// - 告诉别的设备：标记 `Mark.remote`（后写的算），手机据此把这台 Mac 显示成不可遥控，发之前就拦下（`remoteOffMac`）。
public final class RemoteControl: Sendable {
  private let state = Mutex(true)

  init() {}

  public var allowed: Bool { state.withLock { $0 } }

  public func allow(_ allowed: Bool) { state.withLock { $0 = allowed } }

  public static let refusal = ShownText("这台 Mac 已关闭手机遥控，没有执行")
}

extension CueStore {
  static let arrivedTables: Set<Table> = [.deliveryRequests, .cueMessages]

  /// 经同步新落库的一行：记下是别的设备写的。
  func markArrived(_ table: Table, _ id: String) throws {
    guard Self.arrivedTables.contains(table) else { return }
    let turnedAway = table == .cueMessages && !remote.allowed
    try db.run("UPDATE \(table.rawValue) SET arrived = ? WHERE id = ?", [turnedAway ? 2 : 1, id])
  }

  /// 这条投送请求是别的设备写的，而这台 Mac 关着手机遥控：不执行，以 `RemoteControl.refusal` 回绝。
  public func refusesRemote(_ request: UUID) throws -> Bool {
    guard !remote.allowed else { return false }
    return try db.first("SELECT arrived IS NOT NULL FROM deliveryRequests WHERE id = ?", [request]) { $0.bool(0) } ?? false
  }

  /// 在 Mac 上把开关的现状告诉别的设备：与最近一次说的不同才写。
  public func publishRemote(host: String, allowed: Bool) throws {
    try write {
      guard try remoteAllowed(host) != allowed else { return }
      try putMark(.remote(host, allowed: allowed), at: stamp)
    }
  }

  /// 那台 Mac 最近一次说的；没说过算开着（默认开）。
  func remoteAllowed(_ host: String) throws -> Bool {
    try db.first(
      "SELECT kind FROM marks WHERE kind IN (?, ?) AND subject = ? ORDER BY modifiedAt DESC LIMIT 1",
      [Mark.remoteOn, Mark.remoteOff, host]) { $0.text(0) != Mark.remoteOff } ?? true
  }

  /// 关了手机遥控的 Mac：名字，没关是 nil。
  public func remoteOffMac(_ host: String) throws -> String? {
    try remoteAllowed(host) ? nil : macAgents(on: host).shownName
  }

  func remoteOffHosts() throws -> Set<String> {
    Set(try db.query(
      """
      SELECT subject FROM marks m WHERE kind = ? AND modifiedAt > COALESCE((SELECT MAX(modifiedAt) FROM marks WHERE kind = ? AND subject = m.subject), 0)
      """, [Mark.remoteOff, Mark.remoteOn]) { $0.text(0) })
  }
}
