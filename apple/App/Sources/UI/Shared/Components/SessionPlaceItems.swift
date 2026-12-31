#if os(macOS)
import AppKit
import CueStore
import SwiftUI
import UniformTypeIdentifiers

/// 会话的工作目录：在编辑器里打开、在终端里接着这个会话、复制路径。会话菜单与会话条的右键菜单共用。
/// 只在会话所在的这台 Mac 上：完整路径只在这台 Mac 的会话索引里（会话记录里同步的 `folder` 只是目录名），点了才去取（`Workspace.workingDirectory`）。
struct SessionPlaceItems: View {
    let session: SessionState
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    var body: some View {
        if session.folder != nil, workspace.livesHere(session) {
            if let editor = FolderEditor.app {
                Button(LocalizedStringResource("在 \(FolderEditor.name(editor)) 中打开", table: "Menu"), icon: .external) { workspace.openFolder(of: session, with: editor) }
            }
            if let kind = session.agent.known, kind.facts.resume != nil, services.agents.status(kind)?.executable != nil {
                // 在跑时不给：接着之前要先让 CuePad 托管的那个进程歇下，两个进程不同时写一个会话
                Button(LocalizedStringResource("在终端里继续", table: "Menu"), icon: .terminal) { workspace.resumeInTerminal(session) }.disabled(session.canStop)
            }
            Button(LocalizedStringResource("复制工作目录路径", table: "Menu"), icon: .copy) { workspace.copyFolder(of: session) }
        }
    }
}

/// 开文件夹用的编辑器：纯文本、源代码两类文件的默认 App 里第一个登记了能开文件夹的（在访达"打开方式 › 全部更改"设过的就是它）。
/// 都开不了文件夹（系统自带的文本编辑、没登记文件夹的 Xcode）时没有。
enum FolderEditor {
    static var app: URL? {
        let folders = Set(NSWorkspace.shared.urlsForApplications(toOpen: .folder))
        return [UTType.plainText, .sourceCode].lazy.compactMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }.first(where: folders.contains)
    }

    /// 访达设了"显示所有文件扩展名"时，系统给的显示名带着 .app
    static func name(_ app: URL) -> String {
        let shown = FileManager.default.displayName(atPath: app.path)
        return shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
    }
}

/// 工作目录所在的 git 分支：从目录往上找 `.git`；它是个文件、指向 `worktrees/` 底下的是 worktree（子模块指向 `modules/`，不算）。
/// 不在分支上（分离的 HEAD）是提交的前 7 位。
nonisolated struct GitHead: Equatable {
    let branch: String
    let worktree: Bool

    @concurrent static func read(_ folder: URL) async -> GitHead? {
        var directory = folder.standardizedFileURL
        while true {
            let dot = directory.appending(path: ".git")
            if let head = try? String(contentsOf: dot.appending(path: "HEAD"), encoding: .utf8) { return parse(head, worktree: false) }
            if let link = try? String(contentsOf: dot, encoding: .utf8), link.hasPrefix("gitdir:") {
                let path = link.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                let gitdir = URL(filePath: path, directoryHint: .isDirectory, relativeTo: directory).standardizedFileURL
                guard let head = try? String(contentsOf: gitdir.appending(path: "HEAD"), encoding: .utf8) else { return nil }
                return parse(head, worktree: gitdir.deletingLastPathComponent().lastPathComponent == "worktrees")
            }
            let parent = directory.deletingLastPathComponent()
            guard parent.path != directory.path else { return nil }
            directory = parent
        }
    }

    private static func parse(_ head: String, worktree: Bool) -> GitHead? {
        let head = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if head.hasPrefix("ref: ") { return GitHead(branch: String(head.dropFirst(5)).replacing(/^refs\/heads\//, with: ""), worktree: worktree) }
        return head.isEmpty ? nil : GitHead(branch: String(head.prefix(7)), worktree: worktree)
    }
}

/// 各会话的工作目录上一次读到在哪个分支（会话胶囊读、画）：再点开同一个会话时胶囊一出来就带着分支，不先短一截再撑开。
@Observable final class GitHeads {
    static let shared = GitHeads()
    var known: [String: GitHead] = [:]
}

extension Workspace {
    /// 会话的工作目录：在线的问桥，不在线的查这台 Mac 的会话索引（刚开的会话可能还没进索引）；会话不在这台 Mac 上时没有。
    func workingDirectory(of session: SessionState) async throws -> URL? {
        guard livesHere(session) else { return nil }
        if let live = services.bridge.slot(sessionID: session.sessionID)?.session.cwd { return live }
        return try await services.store.indexedSession(session.sessionID).flatMap { $0.cwd.hasPrefix("/") ? URL(filePath: $0.cwd, directoryHint: .isDirectory) : nil }
    }

    private func withDirectory(of session: SessionState, _ use: @escaping (URL) async throws -> Void) {
        attempt {
            guard let directory = try await self.workingDirectory(of: session) else { throw SendError.sessionFileMissing }
            try await use(directory)
        }
    }

    func openFolder(of session: SessionState, with editor: URL) {
        withDirectory(of: session) { try await NSWorkspace.shared.open([$0], withApplicationAt: editor, configuration: .init()) }
    }

    func copyFolder(of session: SessionState) {
        withDirectory(of: session) { directory in
            Clipboard.copy(directory.path)
            self.say("已复制")
        }
    }

    /// CuePad 托管着的先歇下（休眠，同会话菜单里那一项），等它停了再在终端里接着：两个进程不同时写一个会话。
    func resumeInTerminal(_ session: SessionState) {
        guard let kind = session.agent.known else { return }
        withDirectory(of: session) { directory in
            var file = self.services.bridge.slot(sessionID: session.sessionID)?.session.sessionFile?.path
            if file == nil { file = try await self.services.store.indexedSession(session.sessionID)?.path }
            guard let file else { throw SendError.sessionFileMissing }
            if session.hosted, session.canEnd {
                let request = try await self.services.end(session)
                if let failure = try await self.services.store.outcome(of: request).failure { throw SendError.notDelivered(failure) }
            }
            await self.services.runtimes[kind]?.released(session.sessionID, last: try await self.services.store.process(of: session.sessionID))
            try await self.services.agents.resumeInTerminal(kind, id: session.sessionID, file: file, in: directory)
        }
    }
}
#endif
