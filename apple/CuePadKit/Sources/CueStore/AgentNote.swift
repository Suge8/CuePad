import CueText
import Foundation

/// CuePad 加在一句话末尾、只给 Agent 看的那一行：他点了名，怎么叫它们来（`SessionBrief.calls`）；或它是谁叫来的（`called`）。
/// 对话里不摆，读会话文件时去掉（`History.Said`）。加在末尾：会话名、各家自己起名都取话的开头，多半还只取前一截。
public enum AgentNote {
  public static let mark = "［CuePad］"

  /// 交给叫来帮忙的那条会话（`CueStore.call`）
  public static func called(by caller: String) -> String {
    mark + String(localized: "用户点名让你来帮忙，上面的话是会话「\(caller)」里的 Agent 替他写的。只做它说的；没说要改的只看不改；别再叫别的 Agent。你这一轮的回答会原样交回给它，要用户决定的事照常问用户。")
  }

  public static func removed(from text: String) -> String {
    guard let newline = text.lastIndex(of: "\n") else { return text }
    // 会话名取的首条消息只有前一截（`SessionName.firstMessageLimit`）：末尾可能只剩半个记号
    let last = text[newline...].dropFirst()
    return last.hasPrefix(mark) || mark.hasPrefix(last) ? String(text[..<newline]) : text
  }
}
