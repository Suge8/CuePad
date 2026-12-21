import Foundation

public enum LiveAddress {
  public static func url(from text: String) -> URL? {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if let port = Int(text) { return (1...65_535).contains(port) ? URL(string: "http://localhost:\(port)") : nil }
    let full = text.contains("://") ? text : (URL(string: "http://" + text).map(isLocal) == true ? "http://" : "https://") + text
    guard let url = URL(string: full), url.host?.isEmpty == false, ["http", "https"].contains(url.scheme?.lowercased()),
      url.port.map({ (1...65_535).contains($0) }) ?? true
    else { return nil }
    // 末尾带点的名字（localhost.）与不带点的是同一个，照不带点的交出去：带点的不算 ATS 放过的本机名，明文 http 载不出（实测 -1022）
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = parts.host, host.count > 1, host.hasSuffix(".") else { return url }
    parts.host = String(host.dropLast())
    return parts.url
  }

  /// 网页引擎打开它时连的是本机或局域网：localhost、.local、回环、私有、链路本地与运营商级 NAT（100.64/10，Tailscale 用它）地址；
  /// 末尾一个点是同一个名字（`localhost.`）。拿不准的都不算：别的名字（没有点的、.lan、.home.arpa）解析到哪由本机的 DNS 与代理决定，
  /// 经搜索域甚至顶级域就能到公网（本机代理的假地址也是）；IPv4 照网页引擎的读法解析（`ipv4`），读不出的不算。
  public static func isLocal(_ url: URL) -> Bool {
    guard ["http", "https"].contains(url.scheme?.lowercased()), var host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return false }
    if host.hasPrefix("[") { host = String(host.dropFirst().dropLast()) }
    if host.hasSuffix(".") { host.removeLast() }
    if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
    var v6 = in6_addr()
    if host.contains(":") {
      guard !host.contains("%"), inet_pton(AF_INET6, host, &v6) == 1 else { return false }
      let bytes = withUnsafeBytes(of: &v6) { Array($0) }
      if bytes == Array(repeating: 0, count: 15) + [1] { return true }
      if bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80 { return true }
      if bytes[0] & 0xfe == 0xfc { return true }
      guard bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff else { return false }
      return isLocal(ipv4: bytes[12...].reduce(0) { $0 << 8 | UInt32($1) })
    }
    return ipv4(host).map(isLocal(ipv4:)) ?? false
  }

  private static func isLocal(ipv4 a: UInt32) -> Bool {
    let (first, second) = (a >> 24, (a >> 16) & 0xff)
    return first == 127 || first == 10 || a == 0 || (first == 172 && (16...31).contains(second)) || (first == 192 && second == 168)
      || (first == 169 && second == 254) || (first == 100 && second & 0xc0 == 64)
  }

  /// 交来的地址不是本机或局域网时给 Agent 的话（命令行与 App 都用它）
  public static func notLocal(_ given: String) -> String {
    "\"\(given)\" isn't a local address: live previews open only addresses on this Mac or the local network (localhost, 127.0.0.1, LAN IPs including Tailscale's 100.64.0.0/10, .local names). "
      + "Other names (.lan, a name without dots) resolve wherever this Mac's DNS and proxy send them, so for a machine on your network use its IP address or its .local name"
  }

  /// 照 WHATWG URL 标准的 IPv4 解析（WebKit 就这样读主机）：最后一段是数（含 0x 开头的）的主机名都按 IPv4 读，每段十进制、0x 十六进制、
  /// 0 开头八进制，可以少于四段（最后一段占满余下的字节），末尾的一个点不算；读不出时网页引擎也打不开它，这里给 nil，不是 IPv4 的主机名同样 nil。
  /// `inet_pton` 只认四段十进制、还把 010 读成 10，与网页引擎读的不是同一个地址。
  static func ipv4(_ host: String) -> UInt32? {
    var parts = host.split(separator: ".", omittingEmptySubsequences: false)
    if parts.count > 1, parts.last == "" { parts.removeLast() }
    guard parts.count <= 4 else { return nil }
    let numbers = parts.map(number)
    guard let last = numbers.last ?? nil, numbers.allSatisfy({ $0 != nil }) else { return nil }
    let leading = numbers.dropLast().compactMap(\.self)
    guard leading.allSatisfy({ $0 <= 255 }), last < UInt64(1) << (8 * (5 - numbers.count)) else { return nil }
    return UInt32(leading.enumerated().reduce(last) { $0 + $1.element << (8 * (3 - $1.offset)) })
  }

  private static func number(_ part: Substring) -> UInt64? {
    var digits = part, radix = 10
    if part.count >= 2, part.lowercased().hasPrefix("0x") {
      digits = part.dropFirst(2)
      radix = 16
    } else if part.count >= 2, part.hasPrefix("0") {
      digits = part.dropFirst()
      radix = 8
    }
    guard !part.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isHexDigit && Int(String($0), radix: 16)! < radix }) else { return nil }
    return digits.isEmpty ? 0 : UInt64(digits, radix: radix)
  }

  public static func shown(_ url: URL) -> String {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = components.host else { return url.absoluteString }
    let port = components.port.map { ":\($0)" } ?? ""
    let path = components.path == "/" ? "" : components.path
    return host + port + path + (components.query.map { "?\($0)" } ?? "")
  }
}

#if os(macOS)
extension CueStore {
  public func liveOwner(_ sessionID: String) throws -> LiveServers.Owner {
    let process = try db.first("SELECT pid, startedAt FROM piProcesses WHERE sessionID = ?", [sessionID]) {
      SessionProcess(pid: Int32($0.int(0)), startedAt: $0.int(1))
    }
    return LiveServers.Owner(process: process, directory: try indexedSession(sessionID)?.cwd)
  }

  public func liveOwners(hosts: [String]) throws -> [String: LiveServers.Owner] {
    guard !hosts.isEmpty else { return [:] }
    let marks = Array(repeating: "?", count: hosts.count).joined(separator: ", ")
    let rows = try db.query(
      """
      SELECT s.sessionID, p.pid, p.startedAt, i.cwd FROM piSessionStates s
      LEFT JOIN piProcesses p ON p.sessionID = s.sessionID LEFT JOIN piSessions i ON i.id = s.sessionID
      WHERE s.hostID IN (\(marks)) AND \(WorkState.outsideSQL(WorkState.closed, column: "s.state"))
      """, hosts
    ) { row in
      (row.text(0), LiveServers.Owner(
        process: row.intOrNil(1).map { SessionProcess(pid: Int32($0), startedAt: row.int(2)) }, directory: row.textOrNil(3)))
    }
    return Dictionary(rows, uniquingKeysWith: { first, _ in first })
  }
}
#endif
