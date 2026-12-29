import Foundation

/// 装灵感的文件夹：库里是一张 `folderAt` 有值的卡，正文就是名字。
public struct IdeaFolder: Identifiable, Equatable, Sendable {
  public let card: Card

  public init?(_ card: Card) {
    guard card.isFolder else { return nil }
    self.card = card
  }

  public var id: UUID { card.id }
  public var projectID: UUID { card.projectID }
  public var name: String { card.body }
  public var isArchived: Bool { card.archivedAt != nil }

  /// 同 `CueStore.filed`：能读到的文件夹都没删。
  public func holds(_ card: Card) -> Bool { card.folderID == id && card.projectID == projectID }
}

extension [IdeaFolder] {
  public func holding(_ card: Card) -> IdeaFolder? { card.folderID == nil ? nil : first { $0.holds(card) } }
}

/// 一个文件夹从外面看：里面几条，最近写的几条。
public struct FolderPeek: Equatable, Sendable {
  public internal(set) var count: Int
  public internal(set) var recent: [Card]
}

/// 项目页的墙：没放进文件夹的灵感与文件夹（`cards`），每个文件夹露出的几条；空文件夹没有 `peeks`。
public struct IdeaWall: Equatable, Sendable {
  public let cards: [Card]
  public let peeks: [UUID: FolderPeek]
}

extension CueStore {
  public func folders() throws -> [IdeaFolder] {
    try select(Card.self, where: "folderAt IS NOT NULL AND (\(Self.cardVisible))", orderBy: "id").compactMap(IdeaFolder.init)
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  public func ideas(in folder: UUID) throws -> [Card] {
    try select(Card.self, where: "folderID = ? AND (\(Self.cardVisible)) AND archivedAt IS NULL AND \(Self.filed())", [folder], orderBy: "sortKey, id")
  }

  /// 单看一个文件夹露出的几条（归档里的，项目的墙上没有它）。
  public func peek(_ folder: UUID, papers: Int) throws -> FolderPeek {
    let held = try ideas(in: folder).sorted { $0.modifiedAt > $1.modifiedAt }
    return FolderPeek(count: held.count, recent: Array(held.prefix(papers)))
  }

  public func wall(in project: UUID, peeking papers: Int) throws -> IdeaWall {
    let ideas = "(\(Self.cardActive)) AND (\(Self.looseIdea)) AND projectID = ?1"
    var peeks: [UUID: FolderPeek] = [:]
    let filed = try db.query(
      """
      SELECT * FROM (
        SELECT \(Card.selection), COUNT(*) OVER held AS held, ROW_NUMBER() OVER (held ORDER BY \(Card.edited) DESC, id) AS place
        FROM cards WHERE \(ideas) AND \(Self.filed()) WINDOW held AS (PARTITION BY folderID))
      WHERE place <= ?2 ORDER BY place
      """, [project, papers]
    ) { (card: Card(row: $0), held: Int($0.int($0.index(of: "held")!))) }
    for (card, held) in filed { peeks[card.folderID!, default: FolderPeek(count: held, recent: [])].recent.append(card) }
    return IdeaWall(cards: try select(Card.self, where: "\(ideas) AND NOT \(Self.filed())", [project], orderBy: "sortKey, id"), peeks: peeks)
  }
}
