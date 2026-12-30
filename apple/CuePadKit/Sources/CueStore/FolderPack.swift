import Foundation

/// 项目文件夹里的一份文件。
public struct FolderFile: Codable, Equatable, Sendable, Identifiable {
  public enum Kind: String, Codable, Sendable {
    /// 正文在包里；先到的那一份里可能还只有名字（`isComing`）
    case text = "t"
    /// 包里是小图；本来就小的是原图
    case picture = "p"
    /// 只有名字与大小
    case other = "o"
    /// 私钥：只有名字，内容不送
    case secret = "s"
    /// 同一个仓库另开的一处工作目录（git worktree），内容是它的名字；它里面改过的几份各是一份，路径接在它后面
    case branch = "b"
    /// 底下几层有、现在没了
    case gone = "x"

    /// 更新的 Mac 多出来的种类，当只有名字的看
    public init(from decoder: any Decoder) throws { self = try Self(rawValue: decoder.singleValueContainer().decode(String.self)) ?? .other }
  }

  public let path: String
  public let kind: Kind
  public let bytes: Int
  /// 改动时刻（纳秒）：与大小一起认它变没变
  public let stamp: Int
  /// 改了哪几行，从 1 数：文件夹自己的是上一次改的，另开的目录里的是从分出来算起
  public let lines: [ClosedRange<Int>]?
  fileprivate(set) var chunk = 0
  fileprivate(set) var offset = 0
  fileprivate(set) var length = 0

  public init(path: String, kind: Kind, bytes: Int = 0, stamp: Int = 0, lines: [ClosedRange<Int>]? = nil) {
    (self.path, self.kind, self.bytes, self.stamp, self.lines) = (path, kind, bytes, stamp, lines)
  }

  public var id: String { path }
  /// 包里带的就是原件
  public var isWhole: Bool { length == bytes }
  /// 正文还在路上：这一份先到的只有名字
  public var isComing: Bool { kind == .text && length == 0 && bytes > 0 }
  public var modified: Date { Date(timeIntervalSince1970: Double(stamp) / 1e9) }

  private enum CodingKeys: String, CodingKey {
    case path = "p", kind = "k", bytes = "b", stamp = "s", lines = "l", chunk = "c", offset = "o", length = "n"
  }
}

/// 一批文件压成的一包：开头是名单，后面是各份内容按路径顺序切成的块，逐块压。读一份只解它所在的那一块。
/// 块切到 256 KB：再大省不下多少（实测 1 MB 一块只小 4%），读一份却慢几倍。压法用 LZFSE：比 zlib 小、解开快三到五倍。
public struct FolderPack: Sendable {
  public static let format = "cpfolder"
  private static let chunkSize = 256 << 10

  private struct Head: Codable {
    var chunks: [Int]
    var files: [FolderFile]
  }

  public let files: [FolderFile]
  private let chunks: [Range<Int>]
  private let data: Data

  public static func build(_ contents: [(file: FolderFile, body: Data)]) throws -> Data {
    var chunks: [Data] = [], open = Data(), files: [FolderFile] = []
    for (file, body) in contents.sorted(by: { $0.file.path < $1.file.path }) {
      if !open.isEmpty, open.count + body.count > chunkSize {
        chunks.append(open)
        open = Data()
      }
      var file = file
      (file.chunk, file.offset, file.length) = (chunks.count, open.count, body.count)
      files.append(file)
      open += body
    }
    if !open.isEmpty { chunks.append(open) }
    let packed = try chunks.map { try ($0 as NSData).compressed(using: .lzfse) as Data }
    let head = try (JSONEncoder().encode(Head(chunks: packed.map(\.count), files: files)) as NSData).compressed(using: .lzfse) as Data
    var out = Data()
    withUnsafeBytes(of: UInt32(head.count).littleEndian) { out.append(contentsOf: $0) }
    out += head
    packed.forEach { out += $0 }
    return out
  }

  public init(contentsOf file: URL) throws { try self.init(Data(contentsOf: file, options: .mappedIfSafe)) }

  public init(_ data: Data) throws {
    guard data.count >= 4 else { throw CocoaError(.fileReadCorruptFile) }
    let start = data.startIndex + 4, size = Int(data[data.startIndex..<start].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
    guard data.endIndex - start >= size else { throw CocoaError(.fileReadCorruptFile) }
    let head = try JSONDecoder().decode(Head.self, from: (data[start..<start + size] as NSData).decompressed(using: .lzfse) as Data)
    var at = start + size
    chunks = head.chunks.map { count in
      defer { at += count }
      return at..<at + count
    }
    guard at <= data.endIndex else { throw CocoaError(.fileReadCorruptFile) }
    files = head.files
    self.data = data
  }

  public var byteCount: Int { data.count }

  public func body(_ file: FolderFile) -> Data {
    guard file.length > 0, let whole = chunk(file.chunk) else { return Data() }
    return whole.subdata(in: file.offset..<file.offset + file.length)
  }

  public var byPath: [String: (file: FolderFile, body: Data)] {
    let whole = chunks.indices.map { chunk($0) ?? Data() }
    return Dictionary(files.map { file in
      (file.path, (file, file.length > 0 ? whole[file.chunk].subdata(in: file.offset..<file.offset + file.length) : Data()))
    }) { $1 }
  }

  private func chunk(_ index: Int) -> Data? { try? (data[chunks[index]] as NSData).decompressed(using: .lzfse) as Data }

  /// 哪几份正文里有这几个字、在哪一行；几块并着解、并着找。
  func lines(with words: Data, where wanted: (FolderFile) -> Bool) -> [FolderHit] {
    let byChunk = Dictionary(grouping: files.filter { $0.kind == .text && $0.length > 0 && wanted($0) }, by: \.chunk)
    let order = Array(byChunk), found = Found()
    DispatchQueue.concurrentPerform(iterations: order.count) { index in
      let (number, files) = order[index]
      guard let whole = chunk(number) else { return }
      let folded = whole.foldedASCII()
      guard folded.range(of: words) != nil else { return }
      found.add(files.compactMap { file in
        let span = file.offset..<file.offset + file.length
        return folded.range(of: words, in: span).map { FolderHit(file: file, at: $0.lowerBound, in: whole, span) }
      })
    }
    return found.hits
  }

  private final class Found: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var hits: [FolderHit] = []
    func add(_ more: [FolderHit]) { lock.withLock { hits += more } }
  }
}

/// 搜到的一份：名字对上的没有行。
public struct FolderHit: Equatable, Sendable, Identifiable {
  public let file: FolderFile
  public let line: Int?
  public let text: String?
  public var id: String { file.path }

  init(_ file: FolderFile) { (self.file, line, text) = (file, nil, nil) }

  fileprivate init(file: FolderFile, at: Int, in whole: Data, _ span: Range<Int>) {
    let newline = UInt8(ascii: "\n")
    let start = whole[span.lowerBound..<at].lastIndex(of: newline).map { $0 + 1 } ?? span.lowerBound
    let end = whole[at..<span.upperBound].firstIndex(of: newline) ?? span.upperBound
    self.file = file
    line = whole[span.lowerBound..<start].count { $0 == newline } + 1
    let from = (max(start, at - 40)..<at).first { $0 == start || whole[$0].opensWord(after: whole[$0 - 1]) } ?? at
    let to = whole[..<min(end, at + 120)].lastIndex { $0.opensCharacter } ?? end
    text = String(decoding: whole[from..<(at + 120 < end ? to : end)], as: UTF8.self).trimmingCharacters(in: .whitespaces)
  }
}

extension UInt8 {
  /// UTF-8 的后续字节都是 10xxxxxx
  fileprivate var opensCharacter: Bool { self & 0xC0 != 0x80 }
  private var isLetter: Bool { (self | 0x20) &- 97 < 26 || self &- 48 < 10 || self == UInt8(ascii: "_") }
  /// 英文按词，别的文字按字
  fileprivate func opensWord(after before: UInt8) -> Bool { isLetter ? !before.isLetter : self > 0x7F && opensCharacter }
}

extension Data {
  fileprivate func foldedASCII() -> Data {
    var folded = self
    folded.withUnsafeMutableBytes { bytes in
      for index in bytes.indices where bytes[index] &- 65 < 26 { bytes[index] |= 0x20 }
    }
    return folded
  }

  static func folded(_ words: String) -> Data { Data(words.utf8).foldedASCII() }
}
