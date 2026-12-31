#if os(macOS)
import CueStore
import Foundation

/// 不在这台 Mac 的浏览器里也能登完的登录：命令行给出登录页，登完要么它自己知道，要么把网页给的码写回它的输入。
public struct AwayLogin: Sendable, Equatable {
    let arguments: [String]
    /// 登完网页给一个码，要带回来
    var returnsCode = false

    /// 命令行印的那段话里的登录页，还没印全时没有
    func page(in output: String) -> LoginPage? {
        let plain = output.replacing(/\u{1B}\[[0-9;]*m/, with: "")
        guard let found = plain.firstMatch(of: /https:\/\/\S+(?=\s)/), let url = URL(string: String(found.output)) else { return nil }
        if returnsCode { return LoginPage(url: url, code: .returned) }
        guard let code = plain[found.range.upperBound...].firstMatch(of: /\b[A-Z0-9]{4}-[A-Z0-9]{4,5}\b/) else { return nil }
        return LoginPage(url: url, code: .shown(String(code.output)))
    }
}

extension AgentIntegration {
    /// 交出还在等他登完的进程与登录页；没等到登录页就结束它。Grok 把登录页印在错误输出里，两边并成一路读。
    /// `BROWSER`：Claude Code 起来就在这台 Mac 上开浏览器，人不在它跟前。
    public func startAwayLogin(_ kind: AgentKind, _ login: AwayLogin, executable: URL) async throws -> (process: ChildProcess, page: LoginPage) {
        let environment = await locate().environment(launching: executable, overrides: paths.launchEnvironment(of: kind)).merging(["BROWSER": "/usr/bin/true"]) { $1 }
        let process = try await ChildProcess(
            URL(filePath: "/bin/sh"), ["-c", #"exec "$0" "$@" 2>&1"#, executable.path] + paths.launchArguments(of: kind, login.arguments),
            environment: environment, placement: .group, input: .pipe, output: .raw, keepErrors: false)
        let page = await withTaskGroup(of: LoginPage?.self) { group in
            group.addTask {
                var said = Data()
                for await chunk in process.output {
                    said += chunk
                    if let page = login.page(in: String(decoding: said, as: UTF8.self)) { return page }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: Self.pageLimit)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next()!
        }
        guard let page else {
            process.end()
            throw AwayLoginError.noPage
        }
        return (process, page)
    }

    /// 把网页给的码写回去，交回登没登成
    public func finishAwayLogin(_ process: ChildProcess, code: String) async -> Bool {
        process.write(Data(code.trimmingCharacters(in: .whitespacesAndNewlines).utf8))
        guard await process.exited(within: Self.codeLimit) else {
            process.end()
            return false
        }
        return process.status == 0
    }

    private static let pageLimit = Duration.seconds(30)
    private static let codeLimit = Duration.seconds(60)
}

public enum AwayLoginError: LocalizedError {
    case noPage

    public var errorDescription: String? { String(localized: "没有拿到登录页，请重试") }
}
#endif
