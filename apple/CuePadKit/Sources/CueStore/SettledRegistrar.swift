import Observation
import Synchronization

/// 值要变了的通知，通知到没有人再读旧值为止，才写进新值。
/// 系统的只通知一遍，会丢更新（不带本 App 代码的三十行就能复现，iOS 26.5、27.0、macOS 27.3 每次都丢）：前一笔改动带的动画不同、还没画时，SwiftUI 收到通知先把它当场画完，
/// 画到的视图读到旧值、重新登记；其间有视图又改了自己的状态，下一个视图收到通知时再画一遍，刚通知过的几个也按旧值画掉了，新登记的又赶不上这一遍，从此停在旧值。
/// 否决过先写值再通知：前一笔就带着新值画，两笔各自的动画混在一起。
/// 用 `@Observable` 的模块各放一份 `Observation.swift`（App、CueBridge）宏才走这里；漏了照样编得过，那个模块里的值变了视图偶尔停在旧值。
public struct SettledRegistrar: ~Copyable, Sendable {
  private let registrar = ObservationRegistrar()
  private let notifying = Atomic(0)
  private let rereads = Atomic(0)
  private static let changing = Atomic(0)

  /// 有值正要变。这时 SwiftUI 可能当场画界面，画的那一趟里跑的（`onChange`、`task`）就插在改值的那一件中间：要改同一样东西的先记着，等它办完。
  public static var isChanging: Bool { changing.load(ordering: .relaxed) > 0 }

  public init() {}

  public func access<Subject: Observable, Member>(_ subject: Subject, keyPath: KeyPath<Subject, Member>) {
    if notifying.load(ordering: .relaxed) > 0 { rereads.add(1, ordering: .relaxed) }
    registrar.access(subject, keyPath: keyPath)
  }

  public func willSet<Subject: Observable, Member>(_ subject: Subject, keyPath: KeyPath<Subject, Member>) {
    notifying.add(1, ordering: .relaxed)
    Self.changing.add(1, ordering: .relaxed)
    defer {
      notifying.subtract(1, ordering: .relaxed)
      Self.changing.subtract(1, ordering: .relaxed)
    }
    var heard: Int
    repeat {
      heard = rereads.load(ordering: .relaxed)
      registrar.willSet(subject, keyPath: keyPath)
    } while rereads.load(ordering: .relaxed) != heard
  }

  public func didSet<Subject: Observable, Member>(_ subject: Subject, keyPath: KeyPath<Subject, Member>) {
    registrar.didSet(subject, keyPath: keyPath)
  }

  public func withMutation<Subject: Observable, Member, Result>(
    of subject: Subject, keyPath: KeyPath<Subject, Member>, _ mutation: () throws -> Result
  ) rethrows -> Result {
    willSet(subject, keyPath: keyPath)
    defer { didSet(subject, keyPath: keyPath) }
    return try mutation()
  }
}
