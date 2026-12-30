import Foundation

/// 同一个仓库另开的一处工作目录（git worktree），还没合进项目文件夹的几份。
public struct FolderBranch: Sendable, Identifiable {
  /// 从项目文件夹怎么走过去
  public let path: String
  /// 分支名；没挂分支的是开在里面的那个会话的名字
  public let name: String
  /// 按路径排，接在 `path` 后面
  public let files: [FolderFile]
  /// 最近一次改动
  public let modified: Date

  public var id: String { path }

  fileprivate init(path: String, name: String, files: [FolderFile]) {
    (self.path, self.name) = (path, name)
    self.files = files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    modified = files.map(\.modified).max() ?? .distantPast
  }

  /// 它里面的一份，在项目文件夹里是哪一份
  public func home(of file: FolderFile) -> String { String(file.path.dropFirst(path.count + 1)) }
}

/// 一个文件夹此刻的样子：几包叠起来，同一份以后叠的为准。
public struct FolderView: Sendable {
  private let packs: [FolderPack]
  private let places: [String: (pack: Int, file: FolderFile)]
  /// 另开的几处在哪；一处开在另一处里面的，里面的排在前
  private let roots: [String]
  /// 另开的几处：近的日子在前，同一天的按名字。Agent 正写着的时候也不来回换位置
  public let branches: [FolderBranch]

  /// 先叠的在前
  public init(_ packs: [FolderPack]) {
    self.packs = packs
    var places: [String: (pack: Int, file: FolderFile)] = [:]
    for (index, pack) in packs.enumerated() { for file in pack.files { places[file.path] = (index, file) } }
    self.places = places.filter { $0.value.file.kind != .gone }
    let found = self.places.values.filter { $0.file.kind == .branch }, roots = found.map(\.file.path).sorted { $0.utf8.count > $1.utf8.count }
    self.roots = roots
    let owned = roots.isEmpty ? [:] : Dictionary(grouping: self.places.values.map(\.file)) { file in roots.first(where: file.path.isInside) }
    branches = found.compactMap { pack, root in
      owned[root.path].map { FolderBranch(path: root.path, name: String(decoding: packs[pack].body(root), as: UTF8.self), files: $0) }
    }.sorted { one, other in
      Calendar.current.isDate(one.modified, inSameDayAs: other.modified) ? one.name.localizedStandardCompare(other.name) == .orderedAscending : one.modified > other.modified
    }
  }

  /// 送过来的每一份，连同另开的几处
  public var everything: some Collection<FolderFile> { places.values.lazy.map(\.file) }

  /// 项目文件夹自己的
  public var files: some Collection<FolderFile> { everything.filter { [roots] file in file.kind != .branch && !roots.contains(where: file.path.isInside) } }

  /// 摆给人看时在哪：另开的目录里的说得出是哪一处，路径从那一处算起。
  public func spot(_ path: String) -> (branch: FolderBranch?, path: String) {
    guard let root = roots.first(where: path.isInside) else { return (nil, path) }
    return (branches.first { $0.path == root }, String(path.dropFirst(root.count + 1)))
  }

  public func file(_ path: String) -> FolderFile? { places[path]?.file }

  public func body(_ path: String) -> Data? { places[path].map { packs[$0.pack].body($0.file) } }

  public func text(_ path: String) -> String? {
    guard let file = file(path), file.kind == .text, !file.isComing else { return nil }
    return body(path).map { String(decoding: $0, as: UTF8.self) }
  }

  /// 最近改过的几份
  public func latest(_ count: Int) -> [FolderFile] {
    var latest: [FolderFile] = []
    for file in everything where file.kind == .text || file.kind == .picture {
      if latest.count == count, latest[count - 1].stamp >= file.stamp { continue }
      latest.insert(file, at: latest.firstIndex { $0.stamp < file.stamp } ?? latest.count)
      if latest.count > count { latest.removeLast() }
    }
    return latest
  }

  /// 名字对上的在前，正文里有的在后；空格隔开的几个词，名字里要都有。
  public func find(_ words: String, limit: Int = 60) -> [FolderHit] {
    let words = words.trimmingCharacters(in: .whitespaces).lowercased(), terms = words.split(separator: " ")
    guard let first = terms.first else { return [] }
    let named = everything.filter { file in
      let path = spot(file.path).path.lowercased()
      return file.kind != .branch && terms.allSatisfy { path.contains($0) }
    }.map { file in
      let name = file.path.lastPart.lowercased()
      return (rank: name.hasPrefix(first) ? 0 : name.contains(first) ? 1 : 2, file: file)
    }.sorted { ($0.rank, $0.file.path.utf8.count, $0.file.path) < ($1.rank, $1.file.path.utf8.count, $1.file.path) }.prefix(limit).map { FolderHit($0.file) }
    guard words.utf8.count > 1, named.count < limit else { return named }
    let seen = Set(named.map(\.id)), needle = Data.folded(words)
    let inside = packs.enumerated().flatMap { index, pack in pack.lines(with: needle) { !seen.contains($0.path) && places[$0.path]?.pack == index } }
    return named + inside.sorted { $0.file.stamp > $1.file.stamp }.prefix(limit - named.count)
  }
}

/// 照文件夹一层层排好的树。
public struct FolderTree: Sendable {
  public struct Level: Sendable {
    public fileprivate(set) var folders: [String] = []
    public fileprivate(set) var files: [FolderFile] = []
    public var isEmpty: Bool { folders.isEmpty && files.isEmpty }
  }

  private var levels = ["": Level()]

  public init(_ view: FolderView) {
    for file in view.files {
      let folder = file.path.parentPath
      open(folder)
      levels[folder]!.files.append(file)
    }
    for (path, level) in levels {
      levels[path]!.folders = level.folders.map(collapsed).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
      levels[path]!.files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
  }

  public func level(_ path: String) -> Level { levels[path] ?? Level() }

  private mutating func open(_ folder: String) {
    guard levels[folder] == nil else { return }
    levels[folder] = Level()
    open(folder.parentPath)
    levels[folder.parentPath]!.folders.append(folder)
  }

  /// 只套着一个文件夹的并成一行（`apple/App/Sources`），少点几下。
  private func collapsed(_ folder: String) -> String {
    var folder = folder
    while let level = levels[folder], level.files.isEmpty, level.folders.count == 1 { folder = level.folders[0] }
    return folder
  }
}

extension String {
  fileprivate func isInside(_ folder: String) -> Bool { utf8.starts(with: folder.utf8) && utf8.dropFirst(folder.utf8.count).first == UInt8(ascii: "/") }

  public var parentPath: String { lastIndex(of: "/").map { String(self[..<$0]) } ?? "" }
  public var lastPart: String { lastIndex(of: "/").map { String(self[index(after: $0)...]) } ?? self }
}
