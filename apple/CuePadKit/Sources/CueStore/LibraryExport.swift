import CueText
import Foundation

/// 导出全部内容（设置里的"导出"，三端同一份写法）：一个文件夹，离开 CuePad 也读得懂——每个项目一个文件夹，任务是一份勾选清单，
/// 每条灵感一个 Markdown 文件，放在文件夹里的在同名的子文件夹里（日期在开头的 front matter 里），附件是原文件，集中在一个文件夹（`Writer.attachmentsName`），正文里的引用改成指向它的相对链接；Cue 记得的事与和 Cue 的对话各一份。
/// 回收站里的不导出；会话的对话记录是各家 Agent 自己的文件（`~/.claude`、`~/.codex`…），不在这里。
public struct LibraryExport: Sendable {
  let projects: [Project]
  let cards: [Card]
  let memory: [CueMemoryLine]
  let conversation: [CueMessage]

  public struct Outcome: Sendable, Equatable {
    public let folder: URL
    /// 正文引用了、但这台设备上没有也没能下载到的附件个数：链接照写，文件缺着。
    public let missing: Int
  }

  public var isEmpty: Bool { cards.isEmpty && memory.isEmpty && conversation.isEmpty && projects.allSatisfy { $0.intro?.isEmpty ?? true } }

  /// `attachment` 交出附件在本机的文件（不在本机的先下载）；抛错的算缺失，不中断导出。
  @concurrent public func write(
    into parent: URL, at date: Date, attachment: @escaping @Sendable (String) async throws -> URL
  ) async throws -> Outcome {
    let files = FileManager.default
    let folder = Self.unique(parent.appending(path: "CuePad " + Self.stamp(date), directoryHint: .isDirectory))
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    var writer = Writer(root: folder, cards: cards)
    var projectNames: Set<String> = []
    for project in projects {
      let name = Self.claim(Self.fileName(project.shownName, fallback: Project.untitled), in: &projectNames)
      try writer.project(project, in: folder.appending(path: name, directoryHint: .isDirectory))
    }
    try writer.cue(memory: memory, conversation: conversation)
    var missing = 0
    let attachments = folder.appending(path: Writer.attachmentsName, directoryHint: .isDirectory)
    if !writer.attachments.isEmpty { try files.createDirectory(at: attachments, withIntermediateDirectories: true) }
    for (key, name) in writer.attachments.sorted(by: { $0.value < $1.value }) {
      try Task.checkCancellation()
      do { try files.copyItem(at: try await attachment(key), to: attachments.appending(path: name)) } catch is CancellationError { throw CancellationError() } catch { missing += 1 }
    }
    return Outcome(folder: folder, missing: missing)
  }

  /// 存成文件用的名字：去掉文件系统不认的字符与换行，按 UTF-8 截到 180 字节（APFS 上限 255，给序号与扩展名留位）；空了用 `fallback`。
  public static func fileName(_ title: String, fallback: String) -> String {
    let cleaned = title.unicodeScalars.map { scalar in
      CharacterSet.controlCharacters.contains(scalar) || "/\\:*?\"<>|".unicodeScalars.contains(scalar) ? " " : String(scalar)
    }.joined().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    var name = "", bytes = 0
    for character in cleaned {
      let size = String(character).utf8.count
      guard bytes + size <= 180 else { break }
      name.append(character)
      bytes += size
    }
    let trimmed = name.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
    return trimmed.isEmpty ? fallback : trimmed
  }

  static func claim(_ name: String, extension suffix: String = "", in taken: inout Set<String>) -> String {
    var candidate = name + suffix, n = 2
    while !taken.insert(candidate.lowercased()).inserted {
      candidate = "\(name) \(n)\(suffix)"
      n += 1
    }
    return candidate
  }

  private static func unique(_ url: URL) -> URL {
    var candidate = url, n = 2
    while FileManager.default.fileExists(atPath: candidate.path) {
      candidate = url.deletingLastPathComponent().appending(path: "\(url.lastPathComponent) \(n)", directoryHint: .isDirectory)
      n += 1
    }
    return candidate
  }

  private static func stamp(_ date: Date) -> String {
    date.formatted(.verbatim(
      "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits)",
      timeZone: .current, calendar: Calendar(identifier: .gregorian)))
  }
}

private struct Writer {
  static var attachmentsName: String { String(localized: "所有附件") }
  let root: URL
  let children: [UUID: [Card]]
  let byProject: [UUID: [Card]]
  /// 引到的附件：键 → `附件/` 里的文件名。
  var attachments: [String: String] = [:]
  private var attachmentNames: Set<String> = []

  init(root: URL, cards: [Card]) {
    self.root = root
    let tasks = Set(cards.filter(\.isTask).map(\.id))
    children = Dictionary(grouping: cards.filter { $0.parentID.map(tasks.contains) == true }, by: { $0.parentID! })
    byProject = Dictionary(grouping: cards.filter { $0.parentID.map(tasks.contains) != true }, by: \.projectID)
  }

  mutating func project(_ project: Project, in folder: URL) throws {
    let cards = byProject[project.id] ?? []
    let intro = project.intro?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !cards.isEmpty || !intro.isEmpty else { return }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    if !intro.isEmpty { try save("# \(project.shownName)\n\n\(linked(intro, depth: 1))\n", folder.appending(path: String(localized: "简介") + ".md")) }
    let tasks = cards.filter(\.isTask)
    if !tasks.isEmpty { try save(taskList(tasks, title: project.shownName), folder.appending(path: String(localized: "任务") + ".md")) }
    let ideas = folder.appending(path: String(localized: "灵感"), directoryHint: .isDirectory)
    var names: [URL: Set<String>] = [:]
    func place(archived: Bool) throws -> (url: URL, depth: Int) {
      let place = archived ? ideas.appending(path: String(localized: "归档"), directoryHint: .isDirectory) : ideas
      try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
      return (place, archived ? 3 : 2)
    }
    let held = cards.compactMap(IdeaFolder.init)
    var folders: [UUID: (url: URL, depth: Int)] = [:]
    for folder in held {
      let (parent, depth) = try place(archived: folder.isArchived)
      let name = LibraryExport.claim(LibraryExport.fileName(folder.name, fallback: String(localized: "文件夹")), in: &names[parent, default: []])
      let url = parent.appending(path: name, directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      folders[folder.id] = (url, depth + 1)
    }
    for idea in cards where !idea.isTask && !idea.isFolder {
      let holder = idea.archivedAt == nil ? held.holding(idea).flatMap { folders[$0.id] } : nil
      let (url, depth) = try holder ?? place(archived: idea.archivedAt != nil)
      let name = LibraryExport.claim(
        LibraryExport.fileName(Self.plain(CueSummary.title(of: idea.body)), fallback: String(localized: "灵感")), extension: ".md", in: &names[url, default: []])
      try save(ideaFile(idea, depth: depth), url.appending(path: name))
    }
  }

  mutating func cue(memory: [CueMemoryLine], conversation: [CueMessage]) throws {
    guard !memory.isEmpty || !conversation.isEmpty else { return }
    let folder = root.appending(path: "Cue", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    if !memory.isEmpty {
      let lines = memory.map { "- " + $0.text.replacingOccurrences(of: "\n", with: " ") }
      try save("# " + String(localized: "Cue 的记忆") + "\n\n" + lines.joined(separator: "\n") + "\n", folder.appending(path: String(localized: "记忆") + ".md"))
    }
    if !conversation.isEmpty {
      let entries = conversation.map { message in
        let who = message.author == .known(.you) ? String(localized: "你") : "Cue"
        return "**\(who)** \(Self.minutes(message.createdAt))\n\n" + linked(message.shownText?.text ?? message.text, depth: 1)
      }
      try save("# " + String(localized: "和 Cue 的对话") + "\n\n" + entries.joined(separator: "\n\n") + "\n", folder.appending(path: String(localized: "对话") + ".md"))
    }
  }

  private mutating func taskList(_ tasks: [Card], title: String) -> String {
    var text = "# \(title)\n"
    let groups: [(String, TaskStatus)] = [(String(localized: "进行中"), .inProgress), (String(localized: "待办"), .todo), (String(localized: "已完成"), .done)]
    for (heading, status) in groups {
      let top = tasks.filter { $0.status == status }
      guard !top.isEmpty else { continue }
      text += "\n## \(heading)\n\n"
      for task in top { text += item(task, indent: "") }
    }
    return text
  }

  private mutating func item(_ card: Card, indent: String) -> String {
    let (title, rest) = CueLines.split(card.body)
    let mark = card.status.map { $0 == .done ? "[x] " : "[ ] " } ?? ""
    var text = indent + "- " + mark + linked(title, depth: 1).replacingOccurrences(of: "\n", with: " ") + "\n"
    if let rest {
      let body = linked(rest, depth: 1).split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? "" : indent + "  " + $0 }
      text += "\n" + body.joined(separator: "\n") + "\n\n"
    }
    for child in children[card.id] ?? [] { text += item(child, indent: indent + "  ") }
    return text
  }

  private mutating func ideaFile(_ idea: Card, depth: Int) -> String {
    var meta = ["created: \(Self.iso(idea.createdAt))", "modified: \(Self.iso(idea.edited))"]
    if idea.isPinned { meta.append("pinned: true") }
    if let archived = idea.archivedAt { meta.append("archived: \(Self.iso(archived))") }
    return "---\n" + meta.joined(separator: "\n") + "\n---\n\n" + linked(idea.body, depth: depth) + "\n"
  }

  /// 正文里的附件引用（`cuepad://file/…`）改成 `附件/` 里那份文件的相对链接，`depth` 是这份文件离导出根目录几层。
  private mutating func linked(_ stored: String, depth: Int) -> String {
    CueFormat.linked(stored) { key, name in
      let file = attachments[key] ?? {
        let parts = AttachmentKey.parts(key)
        let base = name.map { (($0 as NSString).deletingPathExtension, ($0 as NSString).pathExtension) }
        let stem = LibraryExport.fileName(base?.0 ?? "", fallback: String(parts?.hash.prefix(12) ?? "file"))
        let ext = (base?.1).flatMap { $0.isEmpty ? nil : $0 } ?? parts?.format ?? ""
        let claimed = LibraryExport.claim(stem, extension: ext.isEmpty ? "" : "." + ext, in: &attachmentNames)
        attachments[key] = claimed
        return claimed
      }()
      return String(repeating: "../", count: depth) + Self.attachmentsName + "/" + file
    }
  }

  private func save(_ text: String, _ url: URL) throws { try Data(text.utf8).write(to: url, options: .withoutOverwriting) }

  private static func plain(_ title: String) -> String {
    title.replacing(/^#{1,6}\s+/, with: "").replacing(/[*_`~]/, with: "")
  }

  private static func iso(_ date: Date) -> String { date.ISO8601Format(Date.ISO8601FormatStyle(timeZone: .current)) }

  private static func minutes(_ date: Date) -> String {
    date.formatted(.verbatim(
      "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
      timeZone: .current, calendar: Calendar(identifier: .gregorian)))
  }
}

extension CueStore {
  /// 导出要写的全部内容：一次读完，写文件（`LibraryExport.write`）不占着库。
  public func libraryExport() throws -> LibraryExport {
    LibraryExport(
      projects: try projects(),
      cards: try select(Card.self, where: Self.cardVisible, orderBy: "sortKey, id"),
      memory: try select(CueMemoryLine.self, where: "remindAt IS NULL AND deletedAt IS NULL", orderBy: Self.lineOrder),
      conversation: try select(CueMessage.self, where: "author IN ('you', 'cue')", orderBy: "createdAt, rowid").inTalkOrder())
  }
}
