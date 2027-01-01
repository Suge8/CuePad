import CueText
import Foundation
import Synchronization

public enum ChatRole: String, Sendable, CaseIterable {
  case user
  case pi
  case system
  case machine
  case answer
  /// 在跑的这一轮里说完了的一拍（`ChatMessage.Tools.say`）
  case beat
}

public struct ChatMessage: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var sessionID: String
  public var seq: Int64
  public var role: Open<ChatRole>
  public var text: String
  public var at: Date
  public internal(set) var storedTools: StoredTools?
  /// 回复：叫起这一轮的是什么时候的事（你的话、子代理交回、Agent 自己报的开工）。没有谁叫、说完又接着做的为空
  public var roundStartedAt: Date?
  public var question: String?
  public var shownText: ShownText?
  public var deliveryID: UUID?
  /// 写进库的时刻，由 `CueStore.insertMessage` 盖上；没写进库的取 `at`。
  public internal(set) var createdAt: Date
  public internal(set) var modifiedAt: Date

  /// 单条正文上限（字符）。实测近 7 天 60 个会话的 2172 条回答：中位 399、p99 2649、最长 6195 字符；
  /// 8000 字符全部容下，最多约 24KB（加密后仍远低于 CloudKit 单条记录 1MB），超长的通常是整段代码或日志，Mac 上看全文
  public static let textLimit = 8_000

  public init(
    sessionID: String, entryID: String, seq: Int64, role: ChatRole, text: String, at: Date, tools: Tools? = nil,
    roundStartedAt: Date? = nil, deliveryID: UUID? = nil, question: String? = nil, shownText: ShownText? = nil
  ) {
    id = Self.recordID(sessionID: sessionID, entryID: entryID)
    self.sessionID = sessionID
    self.seq = seq
    self.role = .known(role)
    self.text = role == .machine ? MessageEnvelope.parse(text).map { MessageEnvelope.clipped($0, limit: Self.textLimit) } ?? Self.clipped(text) : Self.clipped(text)
    self.at = at
    storedTools = tools.map(StoredTools.init)
    self.roundStartedAt = roundStartedAt
    self.deliveryID = deliveryID
    self.question = question
    self.shownText = shownText
    createdAt = at
    modifiedAt = at
  }

  public var notice: ChatNotice? { role == .known(.system) ? ChatNotice(rawValue: text) : nil }

  var isYours: Bool { role == .known(.user) }

  /// 这一轮没做完：被停下，或他拒绝了要用的工具
  var cutsTurn: Bool { notice == .stopped || notice == .declined }

  private static func clipped(_ text: String) -> String {
    guard text.count > textLimit else { return text }
    let tokens = CueFormat.parse(text)
    let length = tokens.reduce(0) { total, token in
      if case .text(let piece) = token { return total + piece.count }
      return total
    }
    guard length > textLimit else { return text }
    var room = textLimit - 1
    var kept: [CueToken] = []
    for token in tokens {
      guard case .text(let piece) = token else {
        kept.append(token)
        continue
      }
      guard room > 0 else { continue }
      kept.append(.text(String(piece.prefix(room))))
      room -= piece.count
      if room <= 0 { kept.append(.text("…")) }
    }
    return CueFormat.serialize(kept)
  }

  public static func recordID(sessionID: String, entryID: String) -> UUID {
    DeterministicID.uuid("pi-message/\(sessionID)/\(entryID)")
  }
}

/// arrival：读进这台的次序，就是 rowid。
extension ChatMessage: Record {
  static let table = Table.piMessages
  static let columns = RecordColumns<ChatMessage>(
    .maintained("arrival", "INTEGER PRIMARY KEY AUTOINCREMENT"), .id(\.id, "UNIQUE"), .plain("sessionID", \.sessionID), .plain("seq", \.seq),
    .plain("role", \.role), .encrypted("text", \.text), .plain("at", \.at), .encrypted("tools", \.storedTools),
    .plain("roundStartedAt", \.roundStartedAt), .plain("deliveryID", \.deliveryID), .plain("createdAt", \.createdAt),
    .plain("modifiedAt", \.modifiedAt), .encrypted("question", \.question), .encrypted("shownText", \.shownText),
  )
  init(row: RecordRow<ChatMessage>) {
    id = row[\.id]
    sessionID = row[\.sessionID]
    seq = row[\.seq]
    role = row[\.role]
    text = row[\.text]
    at = row[\.at]
    storedTools = row[\.storedTools]
    roundStartedAt = row[\.roundStartedAt]
    deliveryID = row[\.deliveryID]
    createdAt = row[\.createdAt]
    modifiedAt = row[\.modifiedAt]
    question = row[\.question]
    shownText = row[\.shownText]
  }

  public var shown: String { shownText?.text ?? text }

  public internal(set) var tools: Tools? {
    get { storedTools?.value }
    set { storedTools = newValue.map(StoredTools.init) }
  }
}

extension ChatMessage {
  /// 这句你的话其实是谁说的（`CueStore.deliveryOrigins`）：他自己说的为 nil。
  public func origin(_ origins: [UUID: DeliveryOrigin]) -> DeliveryOrigin? {
    role == .known(.user) ? deliveryID.flatMap { origins[$0] } : nil
  }

  public func saidByCue(_ origins: [UUID: DeliveryOrigin]) -> Bool { origin(origins) == .cue }
}

extension ChatMessage {
  /// 一条带着的过程，头一次要时才解开：一条会话几千条，摆出来的只有几条。解开过的跟着这一份走，抄到哪都不再解第二遍。
  public struct StoredTools: ColumnValue, Equatable, Sendable {
    private final class Opened: Sendable {
      let stored: String
      private let tools = Mutex<Tools??>(nil)

      init(_ stored: String) { self.stored = stored }

      var value: Tools? {
        tools.withLock { tools in
          if let tools { return tools }
          let opened = Tools(stored: stored)
          tools = .some(opened)
          return opened
        }
      }
    }

    private let opened: Opened

    public var value: Tools? { opened.value }

    init(_ tools: Tools) { opened = Opened(tools.stored) }

    public static func == (a: Self, b: Self) -> Bool { a.opened === b.opened || a.opened.stored == b.opened.stored }

    static var sqlType: String { String.sqlType }
    var sqlValue: SQLValue { opened.stored.sqlValue }
    init?(column: SQLValue) { guard let stored = String(column: column) else { return nil }; opened = Opened(stored) }
  }

  public struct Tools: StoredJSON, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
      case edit, command, read, search, other
      case said
      case talk, start, add, done, stop, ask, leave, schedule

      public var acts: Bool {
        switch self {
        case .edit, .talk, .start, .add, .done, .stop, .ask, .leave, .schedule: true
        case .command, .read, .search, .other, .said: false
        }
      }
    }

    public struct Item: Codable, Equatable, Sendable {
      public var kind: Kind
      public var target: String
      public var failed: Bool
      public var added: Int?
      public var removed: Int?
      public var task: UUID?
      public var name: String?
      public var session: UUID?
      public var memory: UUID?
      public var images: [String]?
      public var cueRequests: [UUID]? = nil
      public var deliveries: [UUID]? = nil
      public var calls: [String]? = nil
      public var detail: ToolCallDetail? = nil
      /// 说的话：说出的时刻；一步：开始的时刻
      public var at: Date? = nil
      public var record: UUID? = nil
      /// 一步用了多久（秒），并成一行的几次加在一起；还没有结果的没有
      public var took: TimeInterval? = nil
      /// Cue 对这一处动手时写给他看的一句：这件事到了哪（`CueNotes`）
      public var note: String? = nil

      public init(
        kind: Kind, target: String, failed: Bool = false, added: Int? = nil, removed: Int? = nil, task: UUID? = nil, name: String? = nil,
        session: UUID? = nil, memory: UUID? = nil, images: [String]? = nil, note: String? = nil
      ) {
        self.kind = kind
        self.target = target
        self.failed = failed
        self.added = added
        self.removed = removed
        self.task = task
        self.name = name
        self.session = session
        self.memory = memory
        self.images = images
        self.note = note
      }

      /// 还在等结果的一步从什么时候开始跑
      public var runningSince: Date? { kind != .said && took == nil ? at : nil }
    }

    public struct Cache: Codable, Equatable, Sendable {
      public var recached: Int?
      public var context: Int
      public var warmUntil: Date?
      public var estimated: Bool?

      public init(recached: Int? = nil, context: Int, warmUntil: Date? = nil, estimated: Bool? = nil) {
        self.recached = recached
        self.context = context
        self.warmUntil = warmUntil
        self.estimated = estimated
      }
    }

    public var steps: Int
    public var cache: Cache? = nil
    public var items: [Item]
    /// 这一轮前面还有几样不在 `items` 里，各拍自成一条（`say`）；`steps` 数的总是整轮
    public private(set) var earlier: Int? = nil
    /// 这是从何时起的那一轮，同它各拍与回答上的 `roundStartedAt`。只有会话那一行带着的过程有；不知道从何时起的没有
    public var since: Date? = nil

    public var images: [String] {
      var seen = Set<String>()
      return items.flatMap { $0.images ?? [] }.filter { seen.insert($0).inserted }
    }

    static let imagesField = "\"images\""

    static let itemLimit = 30
    public static let targetLimit = 120

    /// 一条回答（与 Mac 本机记着的这一轮点开过的，落成回答时带过去）带着的点开详情合计不超过这么多字节（存下的 JSON）。
    /// iCloud 单条记录不能过 1MB，超了这条就传不上、手机停在旧内容。取 1MB 的四分之一：剩下的够回答正文（至多约 24KB）与经过的各行；
    /// 一份详情截断后（`ToolCallDetail.fitted`）常见的几 KB，放得下上百份，最坏的（命令、改动、输出各 8000 个中文字）约 72KB，也放得下三份。
    public static let detailBudget = 256 * 1024

    /// 点开第 `index` 步、写下它的详情；合计过了 `detailBudget` 就丢最早写下的，被丢的那步再点开时重取。
    /// 详情只经这里进记录，别处只按调用带着已有的，所以一条记录不会超预算；单独一份本身不过预算（`ToolCallDetail.fitted`）。
    mutating func open(_ index: Int, with detail: ToolCallDetail, at time: Date) {
      var detail = detail
      detail.openedAt = time
      items[index].detail = detail
      let sizes = items.indices.reduce(into: [Int: Int]()) { sizes, at in
        if let detail = items[at].detail { sizes[at] = JSONColumn.encode(detail).utf8.count }
      }
      var total = sizes.values.reduce(0, +)
      let older = sizes.keys.filter { $0 != index }.sorted { (items[$0].detail?.openedAt ?? .distantPast) < (items[$1].detail?.openedAt ?? .distantPast) }
      for oldest in older where total > Self.detailBudget {
        total -= sizes[oldest] ?? 0
        items[oldest].detail = nil
      }
    }

    func keepingDetails(of old: Tools?) -> Tools {
      guard let old else { return self }
      let details = Dictionary(old.items.compactMap { item in item.calls.flatMap { calls in item.detail.map { (calls, $0) } } }, uniquingKeysWith: { first, _ in first })
      var kept = self
      for index in kept.items.indices { kept.items[index].detail = kept.items[index].calls.flatMap { details[$0] } }
      return kept
    }

    public init(steps: Int = 0, items: [Item] = [], cache: Cache? = nil) {
      self.steps = steps
      self.items = items
      self.cache = cache
    }

    public mutating func record(_ item: Item) {
      guard item.kind != .said else { return items.append(item) }
      steps += 1
      if item.kind.acts || item.note != nil || item.images != nil || items.reversed().prefix(while: { $0.kind != .said }).count < Self.itemLimit { items.append(item) }
    }

    /// 又说了一段：前一拍从此不变，交出来自成一条（`ChatRole.beat`），再前一拍早交过了，这里不再留。跑得再久，每走一步记的、传的都只有最后两拍。
    /// 刚交出来的这一拍还留着：手机上它与会话那一行分两条队列到，先到哪个都不缺一截。
    public mutating func say(_ spoken: Spoken) -> Tools? {
      if let before = earlier, let said = items.lastIndex(where: { $0.kind == .said }) {
        earlier = before + said
        items.removeFirst(said)
      }
      var over = Tools(items: items)
      if !items.isEmpty { earlier = earlier ?? 0 }
      over.earlier = earlier
      var said = Item(kind: .said, target: spoken.text)
      (said.at, said.record) = (spoken.at, spoken.id)
      items.append(said)
      return over.items.isEmpty ? nil : over
    }

    /// 接上自成一条的前面各拍。
    public func following(_ beats: [Tools]) -> Tools {
      func from(_ beat: Tools) -> Int { beat.earlier ?? 0 }
      let before = beats.filter { from($0) < from(self) }.sorted { from($0) < from($1) }
      var whole = self
      whole.items = before.flatMap(\.items) + items
      whole.earlier = from(before.first ?? self) > 0 ? from(before.first ?? self) : nil
      return whole
    }

    /// 在 `time` 说完的回答，那一轮从 `round` 起，是不是它（或它后面的一轮）落成的。会话那一行没带着从何时起的（没更新的 Mac 写的）按先后猜
    public func landed(by time: Date?, of round: Date?) -> Bool {
      if let since, let round { return since.stored <= round.stored }
      guard let time, let began = items.lazy.compactMap(\.at).first else { return false }
      return began.stored <= time.stored
    }

    public var lastSaid: Item? { items.last { $0.kind == .said } }

    public var spoken: [Spoken] { items.compactMap { item in item.kind == .said ? item.record.map { Spoken(id: $0, text: item.target, at: item.at ?? .distantPast) } : nil } }
  }

  /// Agent 说出来的一段。中途说的也有编号，就是它落成回答时的那个：写到的文件按它找（`PreviewItem.id(of:in:)`）。
  public struct Spoken: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let at: Date

    public init(id: UUID, text: String, at: Date) { (self.id, self.text, self.at) = (id, text, at) }
  }

  /// 这一轮说过的，先后照说的顺序，最后一段是回答本身
  public var spoken: [Spoken] { role == .known(.pi) ? (tools?.spoken ?? []) + [Spoken(id: id, text: text, at: at)] : [] }
}
