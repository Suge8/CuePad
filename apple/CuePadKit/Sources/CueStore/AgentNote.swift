import CueText
import Foundation

/// CuePad 加在一句话末尾、只给 Agent 看的一行：他点了名，怎么叫它们来（`SessionBrief.calls`）；它是谁叫来的（`called`）；
/// 它那件任务的内容改了（`SessionBrief.changed`，会话正做着时单独一条）；他说的作品是哪一份（`showing`）。
/// 对话里不摆，读会话文件时去掉（`History.Said`）。加在末尾：会话名、各家自己起名都取话的开头，多半还只取前一截。
public enum AgentNote {
  public static let mark = "［CuePad］"

  /// 交给叫来帮忙的那条会话（`CueStore.call`）
  public static func called(by caller: String) -> String {
    mark + String(localized: "用户点名让你来帮忙，上面的话是会话「\(caller)」里的 Agent 替他写的。只做它说的；没说要改的只看不改；别再叫别的 Agent。你这一轮的回答会原样交回给它，要用户决定的事照常问用户。")
  }

  /// 他引着、批注着的作品各是存下的哪一份：同名的会有好几版，写着的那个路径上的也可能早改过。
  /// 在他说这句话的设备上加，只有会话所在的 Mac 知道它在哪，附件引用交出时才换成路径（`DeliveryMessage`）。
  public static func showing(_ works: [PreviewItem]) -> [String] {
    guard !works.isEmpty else { return [] }
    let files = works.map { CueFormat.fileMarkup(key: $0.key, name: $0.title) }.formatted(.list(type: .and, width: .narrow))
    return [mark + String(localized: "上面说到的作品，用户看的那一版在这里（只读，几份的按说到的先后）：\(files)。你手上同名的文件之后可能改过：先打开它看，他说的以那一版为准，要改就从它改起，写进你自己的文件。")]
  }

  public static func removed(from text: String) -> String {
    var rest = text[...]
    // 会话名取的首条消息只有前一截（`SessionName.firstMessageLimit`）：末尾可能只剩半个记号
    if let newline = rest.lastIndex(of: "\n"), mark.hasPrefix(rest[newline...].dropFirst()) { rest = rest[..<newline] }
    while true {
      let newline = rest.lastIndex(of: "\n")
      guard (newline.map { rest[$0...].dropFirst() } ?? rest).hasPrefix(mark) else { return String(rest) }
      rest = newline.map { rest[..<$0] } ?? ""
    }
  }
}
