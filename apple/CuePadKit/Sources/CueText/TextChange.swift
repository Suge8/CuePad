/// 一份文字改过的一处。
public struct TextChange: Codable, Equatable, Sendable {
    /// 新的从第几行起，从 1 数；只删的，是接上来的那一行
    public let line: Int
    /// 新的有几行；只删的是 0
    public let count: Int
    /// 原来的那几行；只加的是空的
    public let before: [String]

    public init(line: Int, count: Int, before: [String] = []) { (self.line, self.count, self.before) = (line, count, before) }

    private enum CodingKeys: String, CodingKey { case line = "l", count = "n", before = "b" }
}
