import Foundation
import Synchronization

/// 判断一台 Mac 在不在，拿它的在线记录对着哪一刻看。同一个库的读写各实例共用一份。
///
/// 手机挂起、没开着的时候收不到续期：拿此刻的钟量库里的旧记录，每次回来都先说醒着的 Mac 离线，等拉完才改口。
/// 所以经 iCloud 同步的手机（`CloudSync`）只认拉到的事实：
/// - 刚打开、刚回到前台 → `.listening`：还没拉完过一次，库里是上次离开时的样子，谁也不说离线。
/// - 拉完一次 → `.heard`：发出请求那一刻 iCloud 里有的，本机都有了。那时租期已过、或它说过再见，才是真的不在。
/// - 近况收不到（没网、同步停着）→ `.clock`：等不来下一次拉完，照此刻的钟，过了租期就当没了音信。
/// Mac 一直是 `.clock`：自己的记录自己写，有网就每 30 秒拉一次。
package final class Hearing: Sendable {
  enum Ear: Equatable, Sendable {
    case clock
    case listening
    case heard(Date)
  }

  private struct State {
    var follows = false
    var ear = Ear.clock
    var since = Date.distantPast
  }

  private let state = Mutex(State())

  var ear: Ear { state.withLock(\.ear) }

  /// 这个库的近况由 `CloudSync` 拉来：第一次读库之前就要说。
  package func follow(since now: Date) { state.withLock { $0 = State(follows: true, ear: .listening, since: now) } }

  fileprivate func change(_ to: (Ear, _ since: inout Date) -> Ear) {
    state.withLock { if $0.follows { $0.ear = to($0.ear, &$0.since) } }
  }
}

extension CueStore {
  /// 回到前台：拉完一次之前谁也不说离线。没网时照旧看钟，等 `reachMacs` 说通了再等那一次。
  public func returnToMacs() {
    let now = timing.now()
    hear { ear, since in
      guard ear != .clock else { return ear }
      since = now
      return .listening
    }
  }

  /// 近况收不收得到了。又通了多半是本机的话先传了上去，别的设备写的还没拉回来。
  public func reachMacs(_ reachable: Bool) { hear { ear, _ in !reachable ? .clock : ear == .clock ? .listening : ear } }

  /// 拉完一次。`began` 是发出请求的时刻：回到前台之前发出、挂起一阵才拉完的，说的是走之前的事，不算。
  package func heardMacs(asOf began: Date) { hear { ear, since in began >= since ? .heard(began) : ear } }

  /// 库没变、对着看的那一刻变了：谁在线跟着变时，读过在线记录的都重读。
  private func hear(_ change: (Hearing.Ear, inout Date) -> Hearing.Ear) {
    func online() -> [Bool]? { try? select(MacPresence.self, orderBy: "hostID").map(isOnline) }
    let before = online()
    hearing.change(change)
    guard before == nil || online() != before else { return }
    let (commit, subscribers) = subscriptions.committed([.macPresence], nil)
    subscriptions.wake(subscribers.map(\.token), at: commit)
  }

  func isOnline(_ presence: MacPresence) -> Bool {
    switch hearing.ear {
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
