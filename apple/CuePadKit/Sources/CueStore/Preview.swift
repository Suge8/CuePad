import CueText
import Foundation
import UniformTypeIdentifiers

public enum PreviewKind: String, Codable, Sendable, CaseIterable {
  // 顺序即归类的先后：SVG 也是图片、HTML、Markdown 与 diff 也是文本，先认出来的算数
  case web, markdown, image, video, audio, pdf, document, spreadsheet, presentation, model, diff, text

  private var types: [UTType] {
    switch self {
    case .web: [.html, .svg]
    case .markdown: [UTType("net.daringfireball.markdown")].compactMap { $0 }
    case .image: [.image]
    case .video: [.movie]
    case .audio: [.audio]
    case .pdf: [.pdf]
    case .document: ["org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc", "com.apple.iwork.pages.sffpages"].compactMap(UTType.init) + [.rtf]
    case .spreadsheet: ["org.openxmlformats.spreadsheetml.sheet", "com.microsoft.excel.xls", "com.apple.iwork.numbers.sffnumbers"].compactMap(UTType.init)
    case .presentation: ["org.openxmlformats.presentationml.presentation", "com.microsoft.powerpoint.ppt", "com.apple.iwork.keynote.sffkey"].compactMap(UTType.init)
    case .model: [.usdz, .realityFile]
    case .diff: [UTType("public.patch-file")].compactMap { $0 }
    case .text: [.text]
    }
  }

  public var label: String {
    switch self {
    case .web: String(localized: "网页")
    case .markdown: "Markdown"
    case .image: String(localized: "图片")
    case .video: String(localized: "视频")
    case .audio: String(localized: "音频")
    case .pdf: "PDF"
    case .document: String(localized: "文稿")
    case .spreadsheet: String(localized: "表格")
    case .presentation: String(localized: "演示文稿")
    case .model: String(localized: "3D 模型")
    case .diff: String(localized: "改动")
    case .text: String(localized: "文本")
    }
  }

  /// 类型按附件键认（`AttachmentKey.type`）：系统认错的 .ts 等在那里已按文本算，快速查看打开的也是同一份。
  public init?(fileName: String) {
    guard !Self.unreadable.contains(AttachmentKey.format(ofName: fileName)), let type = AttachmentKey.type(ofName: fileName),
      let kind = Self.allCases.first(where: { $0.types.contains { type.conforms(to: $0) } })
    else { return nil }
    self = kind
  }

  /// 系统认得、这里却显示不了的：.svgz 是 gzip 压缩的 SVG，网页预览按原字节载入、不解压。
  private static let unreadable: Set<String> = ["svgz"]
}

/// 会话做出来给用户的一份（界面上叫作品）：Agent 说的话里写到的那份文件（`WorkReference`），存下的是说出那一刻的内容。
public struct PreviewItem: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var sessionID: String
  public var hash: String
  public var name: String
  public var title: String
  public var byteCount: Int
  public var createdAt: Date
  public var modifiedAt: Date

  /// 没取到：不在那个路径、读不了，或太大。正文里那一处写明，别处都不列它。
  public var isMissing: Bool { hash.isEmpty }

  public var kind: PreviewKind? { PreviewKind(fileName: name) }

  public var key: String { AttachmentKey.make(hash: hash, name: name) }

  public init(id: UUID = UUID(), sessionID: String, hash: String, name: String, title: String, byteCount: Int, createdAt: Date) {
    self.id = id
    self.sessionID = sessionID
    self.hash = hash
    self.name = name
    self.title = title
    self.byteCount = byteCount
    self.createdAt = createdAt
    modifiedAt = createdAt
  }
}

extension PreviewItem: Record {
  static let table = Table.previews
  static let columns = RecordColumns<PreviewItem>(
    .id(\.id), .plain("sessionID", \.sessionID), .plain("hash", \.hash), .encrypted("name", \.name), .encrypted("title", \.title),
    .plain("byteCount", \.byteCount), .plain("createdAt", \.createdAt), .plain("modifiedAt", \.modifiedAt),
  )
  init(row: RecordRow<PreviewItem>) {
    id = row[\.id]
    sessionID = row[\.sessionID]
    hash = row[\.hash]
    name = row[\.name]
    title = row[\.title]
    byteCount = row[\.byteCount]
    createdAt = row[\.createdAt]
    modifiedAt = row[\.modifiedAt]
  }
}

extension PreviewItem {
  /// `spoken` 那段话里写到的 `path` 那一份。只由这两样算出，哪台设备算都一样：话里哪一处对着哪一份，不另记。
  public static func id(of path: String, in spoken: ChatMessage.Spoken.ID) -> UUID { DeterministicID.uuid("work/\(spoken.uuidString.lowercased())/\(path)") }

  /// 更新前的会话用命令发来的：编号是随机的，没有哪段话写着它（#932）。
  public var isUnwritten: Bool { !DeterministicID.made(id) }
}

extension AttachmentFiles {
  /// 话里写到的文件当场各存一份：原件之后会改、会删。相对路径从 `directory`（会话的工作目录）算起。没取到的也记一条，话里那一处才写得出为什么。
  public func works(in spoken: ChatMessage.Spoken, of sessionID: String, from directory: String?) -> [PreviewItem] {
    WorkReference.all(in: spoken.text).enumerated().map { index, work in
      let file = URL(filePath: UserHome.expanding(work.path), relativeTo: directory.map { URL(filePath: $0, directoryHint: .isDirectory) }).standardizedFileURL
      let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
      let key = attributes?[.type] as? FileAttributeType == .typeRegular ? try? store(fileAt: file) : nil
      return PreviewItem(
        id: PreviewItem.id(of: work.path, in: spoken.id), sessionID: sessionID, hash: key.flatMap(AttachmentKey.parts)?.hash ?? "",
        name: file.lastPathComponent, title: work.name, byteCount: attributes?[.size] as? Int ?? 0, createdAt: spoken.at.addingTimeInterval(Double(index) / 1000))
    }
  }
}

extension CueStore {
  /// 连同这几份作品一起写。小图先做好（事务里等不了），跟说到它的那段话同一批到手机。
  func write<T>(showing works: [PreviewItem], _ body: () throws -> T) async throws -> T {
    var thumbs: [Thumb] = []
    for work in works where !work.isMissing && Thumb.suits(work.key) {
      if try thumb(work.hash) == nil, let made = await files.makeThumb(of: work.key) { thumbs.append(made) }
    }
    return try write {
      let result = try body()
      try thumbs.forEach(insertThumb)
      return result
    }
  }

  /// 随那段话一起落库，已有的不动：再读一遍会话记录时，原件可能早改了、删了。
  func insertWorks(_ works: [PreviewItem]) throws {
    for work in works where try find(PreviewItem.self, work.id) == nil {
      if !work.isMissing { try registerAttachment(work.key) }
      try insert(work)
    }
  }

  /// 最早的在前；连没取到的一起。
  public func previews(of sessionID: String) throws -> [PreviewItem] {
    try select(PreviewItem.self, where: "sessionID = ?", [sessionID], orderBy: "createdAt, id")
  }

  public func previews(_ ids: some Collection<UUID>) throws -> [UUID: PreviewItem] {
    guard !ids.isEmpty else { return [:] }
    let found = try select(PreviewItem.self, where: "id IN (SELECT value FROM json_each(?))", [Self.idList(ids)])
    return Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
  }
}
