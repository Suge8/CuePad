import CueStore
import Foundation
import Network
import Synchronization

public enum NetworkReturns {
  public static func stream() -> AsyncStream<Void> { monitor.returns.stream() }

  /// 有没有网（路径可用）：订阅时先给此刻的，之后每次路径更新给一次（值可能与上次相同）
  public static func online() -> AsyncStream<Bool> { monitor.online.stream() }

  static var isMetered: Bool { monitor.metered.load(ordering: .relaxed) }

  static var isOnline: Bool { monitor.isOnline }

  private static let monitor = Monitor()

  static func simulateReturn() { monitor.returns.yield(()) }

  /// 测量与调试的断网（`CloudOutage`）：断开时路径当不可用，恢复时报一次网络回来；真路径的更新照收，断开期间报的都是不可用
  static func simulate(online: Bool) {
    monitor.cut.store(!online, ordering: .relaxed)
    monitor.publish()
    if online { simulateReturn() }
  }

  private final class Monitor: Sendable {
    let returns = Broadcast<Void>(bufferingPolicy: .bufferingNewest(1))
    let online = Broadcast<Bool>(latest: true, bufferingPolicy: .bufferingNewest(1))
    let metered = Atomic(false)
    let cut = Atomic(false)
    private let satisfied = Atomic(true)
    private let path = NWPathMonitor()
    /// 开始时报的第一次是此刻的路径，不是回来了：拿它当网络回来，认不了账号的会当场多认一次。
    private let started = Atomic(false)

    init() {
      path.pathUpdateHandler = { update in
        self.metered.store(update.isExpensive || update.isConstrained, ordering: .relaxed)
        self.satisfied.store(update.status == .satisfied, ordering: .relaxed)
        self.publish()
        let first = !self.started.exchange(true, ordering: .relaxed)
        if update.status == .satisfied, !first { self.returns.yield(()) }
      }
      path.start(queue: DispatchQueue(label: "\(AppIdentity.id).network"))
    }

    var isOnline: Bool { satisfied.load(ordering: .relaxed) && !cut.load(ordering: .relaxed) }

    func publish() { online.yield(isOnline) }
  }
}
