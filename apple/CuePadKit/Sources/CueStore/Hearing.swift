import Foundation
import Synchronization

/// 判断一台 Mac 在不在，拿它的在线记录对着哪一刻看。同一个库的读写各实例共用一份，「在不在」只在 `CueStore.isOnline` 定。
///
/// 手机挂起、没开着的时候收不到近况：库里的记录是上次离开时的样子，说过再见的、租期过了的都一样旧，拿它下结论，每次回来都先说醒着的 Mac 离线。
/// 所以经 iCloud 同步的手机（`CloudSync`）上，结论只属于他这一次来：
/// - `.listening`：来了之后还没拉完过一次，谁也不说离线。离开那一刻就回到这里，系统在离开时拍的切换快照也不带旧结论。
/// - `.heard`：来了之后拉完过，对着最近一次发出请求的时刻看：那时租期已过、或它说过再见，才是真的不在。
/// - `.clock`：近况收不到（没网、同步停着），等不来下一次拉完，照此刻的钟，过了租期就当没了音信。Mac 一直是它：自己的记录自己写，有网就每 30 秒拉一次。
///
/// 小组件、灵动岛这些他不在时也摆着的，写最近一次拉到的（`CueStore.asLastHeard`），不管是不是这一次来拉的。
package final class Hearing: Sendable {
  enum Ear: Equatable, Sendable {
    case clock
    case listening
    case heard(Date)
  }

  private struct State {
    var follows = false
    var reachable = true
    /// 他这一次什么时候来的（中途断过的从断的那刻起）：之后发出的拉取才算数。不在时是 nil
    var since: Date?
    var heard: Date?
  }

  private let state = Mutex(State())

  /// 这个库的近况由 `CloudSync` 拉来：第一次读库之前就要说。
  package func follow() { state.withLock { $0.follows = true } }

  fileprivate func arrive(at now: Date) { state.withLock { $0.since = now } }
  fileprivate func leave() { state.withLock { $0.since = nil } }

  fileprivate func reach(_ reachable: Bool, at now: Date) {
    state.withLock {
      $0.reachable = reachable
      if !reachable, $0.since != nil { $0.since = now }
    }
  }

  fileprivate func heard(_ began: Date) {
    state.withLock {
      $0.reachable = true
      $0.heard = max($0.heard ?? began, began)
    }
  }

  var ear: Ear {
    state.withLock { state in
      guard state.follows, state.reachable else { return .clock }
      guard let since = state.since, let heard = state.heard, heard >= since else { return .listening }
      return .heard(heard)
    }
  }

  /// 这次运行还没拉完过的，只认它说没说过再见。
  var lastHeard: Ear { state.withLock { $0.follows && $0.reachable ? .heard($0.heard ?? .distantPast) : .clock } }
}

extension CueStore {
  /// 摆着的界面不等观察、当场重读一遍（`object` 是这个库）
  public static let reread = Notification.Name("CueStore.reread")

  public nonisolated func arrived() { hearing.arrive(at: timing.now()) }

  public nonisolated func left() {
    hearing.leave()
    Task { await presencesChanged() }
  }

  /// 还没拉完过一次：谁在线说不准。
  public nonisolated var awaitsMacs: Bool { hearing.ear == .listening }

  /// 近况收不收得到了。又通了多半是本机的话先传了上去，别的设备写的还没拉回来。
  public func reachMacs(_ reachable: Bool) { judgingAnew { hearing.reach(reachable, at: timing.now()) } }

  /// 拉完一次。`began` 是发出请求的时刻。
  package func heardMacs(asOf began: Date) { judgingAnew { hearing.heard(began) } }

  /// 库没变、对着看的那一刻变了。拉得勤时每几秒一次，谁在线都没变就不叫醒谁。
  private func judgingAnew(_ change: () -> Void) {
    func online() -> [Bool]? { try? select(MacPresence.self, orderBy: "hostID").map(isOnline) }
    let before = online()
    change()
    if before == nil || online() != before { presencesChanged() }
  }

  /// 读过在线记录的都重读。
  private func presencesChanged() {
    let (commit, subscribers) = subscriptions.committed([.macPresence], nil)
    subscriptions.wake(subscribers.map(\.token), at: commit)
  }

  /// 这一段里照最近一次拉到的判断。
  public func asLastHeard<T>(_ read: () throws -> T) rethrows -> T {
    readsLastHeard = true
    defer { readsLastHeard = false }
    return try read()
  }

  func isOnline(_ presence: MacPresence) -> Bool {
    switch readsLastHeard ? hearing.lastHeard : hearing.ear {
    case .listening: return true
    case .heard(let at): return presence.isOnline(at: at)
    case .clock:
      guard presence.isOnline(at: timing.now()) else { return false }
      expire(at: presence.onlineUntil)
      return true
    }
  }

  /// 拉完那一刻还在的几台里最早到租期的时刻：到点还没收到续期，再拉一次才说得准它在不在。
  public func nextMacLapse() throws -> Date? {
    let macs = try select(MacPresence.self)
    guard case .heard = hearing.ear else { return nil }
    return macs.filter(isOnline).map(\.onlineUntil).min()
  }
}
