/// 删除全部数据没走完：断的时候删到了哪。
public struct EraseInterrupted: Error {
  public enum Reached: Sendable {
    case nothing
    /// 删云端的请求发出去了，没等到说全删成的答复。
    case cloudUnconfirmed
    case cloud
    /// 云端与资料库都删了，还剩诊断日志。
    case library
  }

  public enum Cause: Sendable { case unreachable, account, other }

  public let reached: Reached
  public let underlying: any Error

  public init(reached: Reached, underlying: any Error) {
    (self.reached, self.underlying) = (reached, underlying)
  }

  public var cause: Cause {
    switch SyncFault(underlying) {
    case .offline, .wait: .unreachable
    case .account: .account
    case .rejected: .other
    }
  }
}
