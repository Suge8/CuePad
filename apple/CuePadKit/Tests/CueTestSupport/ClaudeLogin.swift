#if os(macOS)
import Foundation

/// 连真模型的 Claude Code（App 的 Cue 评测；Kit 的用例连假模型、不用它）用的登录：Claude Code 自己存在钥匙串里的那条
/// （它自己也经 `security` 读写，读时不弹授权框），不读别家（Pi）的凭据，也不要人动手。只取访问令牌交给隔离测试台起的进程
/// （`CLAUDE_CODE_OAUTH_TOKEN`），不落盘；不在这里刷新：refresh token 只能用一次，测试先刷新就把用户的登录挤掉了，
/// 过期了等 Claude Code 下次用时自己续。
public enum ClaudeLogin {
  public static let tokenCommand = read("accessToken")

  public static var token: String? { run(tokenCommand) }

  /// 令牌到期前，这台 Mac 上别的 Claude Code 会续登录，续完旧令牌随即作废（2026-12 实测 401 "OAuth token revoked"）；
  /// 拿着旧令牌的大脑自己不能续，跨过一次续期就整遍作废。离到期不足 `duration` 就等别人续了再起：每 30 秒看一次到期时刻，
  /// 过了到期 10 分钟还没人续就报错。
  public static func lasting(_ duration: Duration) async throws {
    var told = false
    while let expires = expiresAt, expires.timeIntervalSinceNow < Double(duration.components.seconds) {
      guard expires.timeIntervalSinceNow > -600 else { throw Stale(expires: expires) }
      if !told { print("Claude Code 的登录 \(expires) 到期，撑不过一遍，等它续期") }
      told = true
      try await Task.sleep(for: .seconds(30))
    }
  }

  public struct Stale: Error, CustomStringConvertible {
    let expires: Date
    public var description: String { "Claude Code 的登录 \(expires) 已到期、没人续：开一下 Claude Code 让它续" }
  }

  private static var expiresAt: Date? {
    run(read("expiresAt")).flatMap(Double.init).map { Date(timeIntervalSince1970: $0 / 1000) }
  }

  private static func read(_ key: String) -> String {
    "/usr/bin/security find-generic-password -s 'Claude Code-credentials' -w | /usr/bin/plutil -extract claudeAiOauth.\(key) raw -o - -"
  }

  private static func run(_ command: String) -> String? {
    let process = Process(), output = Pipe()
    process.executableURL = URL(filePath: "/bin/sh")
    process.arguments = ["-c", command]
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    guard let exit = try? ProcessExit(launching: process) else { return nil }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    let value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return exit.blockingValue == 0 && !value.isEmpty ? value : nil
  }
}
#endif
