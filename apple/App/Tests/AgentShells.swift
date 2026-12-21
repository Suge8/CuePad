#if os(macOS)
import Darwin
import Foundation
import Testing

/// 每条会话一个 Agent 进程（`AgentShell`）：会话记着它，命令是它的子进程。几条会话可以记着同一个（`share`，同 OpenCode 的服务进程）。
nonisolated final class AgentShells {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ask-shells-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    private var shells: [String: AgentShell] = [:]

    func shell(of session: String) throws -> AgentShell {
        if let shell = shells[session] { return shell }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let shell = try AgentShell(directory: directory)
        shells[session] = shell
        return shell
    }

    func share(_ shell: AgentShell, with session: String) { shells[session] = shell }

    deinit {
        for shell in shells.values { shell.stop() }
        try? FileManager.default.removeItem(at: directory)
    }
}

/// 一个从标准输入读命令的 `/bin/sh`：每条命令放到后台跑（几条可以同时在跑），输出与退出码写进文件。
nonisolated final class AgentShell {
    let pid: Int32
    private let process = Process()
    private let input = Pipe()
    private let directory: URL

    init(directory: URL) throws {
        self.directory = directory
        process.executableURL = URL(filePath: "/bin/sh")
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardInput = input
        try process.run()
        pid = process.processIdentifier
    }

    func run(_ arguments: [String], environment: [String: String]) throws -> AgentCommand {
        let command = AgentCommand(directory: directory)
        let cuepad = Bundle.main.bundleURL.appending(path: "Contents/Helpers/cuepad").path
        let line = environment.sorted { $0.key < $1.key }.map { "\($0.key)=\(Self.quoted($0.value))" } + ([cuepad] + arguments).map(Self.quoted)
        let code = Self.quoted(command.code.path)
        let script = "( \(line.joined(separator: " ")) >\(Self.quoted(command.out.path)) 2>\(Self.quoted(command.err.path)); echo $? >\(code).tmp; mv \(code).tmp \(code) ) &\n"
        try input.fileHandleForWriting.write(contentsOf: Data(script.utf8))
        return command
    }

    func stop() {
        try? input.fileHandleForWriting.close()
        process.terminate()
    }

    private static func quoted(_ text: String) -> String { "'" + text.replacing("'", with: "'\\''") + "'" }
}

nonisolated final class AgentCommand {
    let out: URL, err: URL, code: URL

    init(directory: URL) {
        let id = UUID().uuidString
        (out, err, code) = (directory.appending(path: "\(id).out"), directory.appending(path: "\(id).err"), directory.appending(path: "\(id).code"))
    }

    func result() async throws -> (code: Int32, out: String, err: String) {
        while !FileManager.default.fileExists(atPath: code.path) { try await Task.sleep(for: .milliseconds(50)) }
        let read = { (url: URL) in (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
        return (Int32(read(code).trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1, read(out), read(err))
    }

    func json() async throws -> [String: Any] {
        let result = try await result()
        #expect(result.code == 0, "\(result.err)")
        return try #require(try JSONSerialization.jsonObject(with: Data(result.out.utf8)) as? [String: Any])
    }
}
#endif
