import CueText
import Synchronization

/// 停下来的一条会话等他定什么：界面外层、通知、灵动岛与小组件、点进去停的那一句都从这里取，各按自己放得下多少取 `line` 或 `notice`。
public enum AwaitedLine: Equatable, Sendable {
  case question(String)
  /// 留给他的那段回答，与里面问他的那一句（`MarkdownBlock.ask`）。
  case reply(String, asked: String?)

  /// 出错、被打断的没有：那段回答是出事之前的。
  public init?(state: Open<WorkState>, question: Question?, detail: String?, reply: String?, asked: (String) -> String? = MarkdownBlock.ask(in:)) {
    switch state.known {
    case .waitingForUser:
      guard let text = question?.text ?? detail else { return nil }
      self = .question(text)
    case .settled:
      guard let reply else { return nil }
      self = .reply(reply, asked: asked(reply))
    default: return nil
    }
  }

  /// 一句话。
  public var line: String? {
    switch self {
    case .question(let text): MarkdownBlock.firstPlainLine(text)
    case .reply(let text, let asked): asked ?? MarkdownBlock.firstSentence(text)
    }
  }

  /// 锁屏通知放得下几行：没有问他的那一句就写整段的开头。
  public var notice: String? {
    switch self {
    case .question(let text): MarkdownBlock.opening(text)
    case .reply(let text, let asked): asked ?? MarkdownBlock.opening(text)
    }
  }
}

extension SessionState {
  /// 他的话没送到、停在原处的没有：那段回答他已经回过了。
  public var awaited: AwaitedLine? {
    stranded != nil ? nil : AwaitedLine(state: state, question: question, detail: detail, reply: lastReply) { asking.line(in: $0) }
  }
}

/// 一段回答里问他的那一句：整段解析一遍才认得出，头一次要时认，认过的跟着这一份走，抄到哪都不再认第二遍。
final class Asking: Sendable, Equatable {
  private let known = Mutex<String??>(nil)

  func line(in reply: String) -> String? {
    known.withLock { known in
      if let known { return known }
      let line = MarkdownBlock.ask(in: reply)
      known = .some(line)
      return line
    }
  }

  static func == (_: Asking, _: Asking) -> Bool { true }
}
