import CueText
import Foundation


public enum CueAuthor: String, Sendable, CaseIterable {
  case you
  case cue
  case note
  case round
  /// 一条会话对 Cue 说的（`CueStore.tellCue`）。是哪条、要不要回话记在 `CueMessage.wake` 上：它就是为这个叫醒 Cue 的
  case session
}

public struct CueMessage: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var author: Open<CueAuthor>
  public var text: String
  public var shownText: ShownText? = nil
  public var shots: [CueShot] = []
  public var urgent: Bool
  public var taskID: UUID?
  public var deliveredAt: Date?
  public var createdAt: Date
  public var modifiedAt: Date
  public var tools: ChatMessage.Tools?
  public var answeredRequests: [UUID]? = nil
  public var wake: CueWake? = nil
  public var places: [String: CuePlace] = [:]
  var notify: CuePush?
  public internal(set) var reachedServer = false

  public var alerts: Bool { author == .known(.cue) && urgent }

  /// 会话对 Cue 说的那一条：哪条会话说的，问它（`asked`）还是告诉它（`told`）
  public var heard: CueStir? {
    if author == .known(.session), case .sessionActivity(let stirs)? = wake { stirs.first } else { nil }
  }

  /// 写下它的那一刻。`createdAt` 是它在对话里排在哪，几台设备的钟差几秒时会往后挪（`CueStore.after`）：和钟比先后看这个。
  /// 之后补记来源（`associateCueReply`）只把 `modifiedAt` 往后推，两者里较早的就是写下的时候。
  public var writtenAt: Date { min(createdAt, modifiedAt) }
  static let writtenAt = "MIN(createdAt, modifiedAt)"
  /// `writtenAt` 不早于 `moment`（SQL 里的一个值），写成用得上 `createdAt` 索引的样子。
  static func written(since moment: String, _ row: String = "cueMessages") -> String {
    "\(row).createdAt >= \(moment) AND \(row).modifiedAt >= \(moment)"
  }
}

extension [CueMessage] {
  /// 对话里的先后，给按 `createdAt` 排好的：他说了之后、Cue 读到之前，Cue 说的又不是答这句的，这句接在那些后面。
  /// 按说的时刻排的话，Cue 正说着时他插的一句落在它那条上面：看着像在答后来这句，读到那一下还把它顶下去一格。
  /// 看答没答这句，不只看读到的时刻：没答上再交一次的，读到的时刻会往后挪，只看它那句就从原处搬走。
  func inTalkOrder() -> [CueMessage] {
    enumerated().map { index, message in
      let above = message.author == .known(.you) ? message.deliveredAt.flatMap { read in
        self[index...].prefix { $0.author != .known(.cue) || $0.writtenAt < read }
          .lastIndex { $0.author == .known(.cue) && $0.answeredRequests?.contains(message.id) == false }
      } : nil
      return (place: (above ?? index, above == nil ? 0 : 1, index), message: message)
    }.sorted { $0.place < $1.place }.map(\.message)
  }
}

/// tools 是一轮的经过，askShots 是做完的结果上挂的图（`CueMessage.shots`），wake 是 Cue 自己醒来的那一轮为什么醒、会话说的那一条怎么叫醒它。
extension CueMessage: Record {
  static let table = Table.cueMessages
  static let columns = RecordColumns<CueMessage>(
    .id(\.id), .plain("author", \.author), .encrypted("text", \.storedText), .plain("urgent", \.urgent), .plain("taskID", \.taskID),
    .plain("deliveredAt", \.deliveredAt), .plain("createdAt", \.createdAt), .plain("modifiedAt", \.modifiedAt), .plain("notify", \.notify),
    .encrypted("tools", \.tools), .encrypted("askShots", \.shots), .plain("wake", \.wake), .encrypted("places", \.placesJSON),
    .encrypted("shownText", \.shownText), .plain("answeredRequests", \.answeredJSON), .maintained("writeSeq", "INTEGER NOT NULL DEFAULT 0"),
    .maintained("arrived", "INTEGER"),
  )

  /// 有 shownText 时原文在它里面，这一列存空串。
  private var storedText: String { shownText == nil ? text : "" }
  private var placesJSON: String? { places.isEmpty ? nil : JSONColumn.encode(places) }
  private var answeredJSON: String? { answeredRequests.map { JSONColumn.encode($0) } }

  init(row: RecordRow<CueMessage>) {
    let shown = row[\.shownText]
    self.init(
      id: row[\.id], author: row[\.author], text: shown?.text ?? row[\.storedText], shownText: shown, shots: row[\.shots], urgent: row[\.urgent],
      taskID: row[\.taskID], deliveredAt: row[\.deliveredAt], createdAt: row[\.createdAt], modifiedAt: row[\.modifiedAt], tools: row[\.tools],
      answeredRequests: JSONColumn.decode([UUID].self, from: row[\.answeredJSON]), wake: row[\.wake],
      places: JSONColumn.decode([String: CuePlace].self, from: row[\.placesJSON]) ?? [:], notify: row[\.notify],
      reachedServer: row.extra("reachedServer"))
  }
}

package enum CuePush: String, Sendable {
  case alert = "cue"
  case wake = "said"
}

public enum CueReport {
  public static func text(task: String, evidence: [String]) -> ShownText {
    ShownText("「\(task)」已完成\n\n\(evidence.map { "- \($0)" }.joined(separator: "\n"))")
  }

  /// `text` 拼进去的那几条结论。拼回去与原文不一样的不是结果，没有结论。
  static func evidence(in shown: ShownText) -> [String] {
    let arguments = shown.arguments
    guard arguments.count == 2 else { return [] }
    let evidence = arguments[1].split(separator: "\n").map { String($0.dropFirst(2)) }
    return text(task: arguments[0], evidence: evidence) == shown ? evidence : []
  }
}

public enum CueAlert {
  static let bodyLimit = 300

  public static func content(name: String?, text: String) -> (title: String, body: String) {
    let plain = CueFormat.plainText(text)
    let body = String(AttributedString(inlineMarkdown: plain).characters).trimmingCharacters(in: .whitespacesAndNewlines).clipped(bodyLimit)
    let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return (name.isEmpty ? CueProfile.defaultName : name, body)
  }
}
