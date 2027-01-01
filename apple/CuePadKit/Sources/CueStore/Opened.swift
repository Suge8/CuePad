import Synchronization

/// 一段原文，连同从它解出来的：头一次要时才解，解过的跟着这一份走，抄到哪都不再解第二遍。
final class Opened<Value: Sendable>: Sendable, Equatable {
  let source: String
  private let open: @Sendable (String) -> Value
  private let opened = Mutex<Value?>(nil)

  init(_ source: String, _ open: @escaping @Sendable (String) -> Value) { (self.source, self.open) = (source, open) }

  var value: Value {
    opened.withLock { opened in
      if let opened { return opened }
      let value = open(source)
      opened = value
      return value
    }
  }

  static func == (a: Opened, b: Opened) -> Bool { a === b || a.source == b.source }
}
