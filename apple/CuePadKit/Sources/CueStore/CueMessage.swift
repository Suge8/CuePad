import CueText
import Foundation


public enum CueAuthor: String, Sendable, CaseIterable {
  case you
  case cue
  case note
  case round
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
}

/// tools 是一轮的经过，askShots 是做完的结果上挂的图（`CueMessage.shots`），wake 是 Cue 自己醒来的那一轮为什么醒。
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
    ShownText("「\(task)」做完了\n\n\(evidence.map { "- \($0)" }.joined(separator: "\n"))")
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
