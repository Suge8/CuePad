import CueStore
import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

/// 会话的工作目录：在编辑器里打开、在终端里接着这个会话（只在会话所在的这台 Mac 上）、复制路径。会话菜单与会话条的右键菜单共用。
struct SessionPlaceItems: View {
    let session: SessionState
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    var body: some View {
        if let folder = session.folder {
            #if os(macOS)
            if session.hostID == services.hostID {
                if let editor = FolderEditor.app {
                    Button("在 \(FileManager.default.displayName(atPath: editor.path)) 中打开", icon: .editFile) { workspace.open(folder, with: editor) }
                }
                if let kind = session.agent.known, services.agents.status(kind)?.executable != nil {
                    // 在跑时不给：接着之前要先让 CuePad 托管的那个进程歇下，两个进程不同时写一个会话
                    Button("在终端里接着", icon: .terminal) { workspace.resumeInTerminal(session) }.disabled(session.canStop)
                }
            }
            #endif
            Button("复制工作目录路径", icon: .copy) {
                Clipboard.copy(folder)
                workspace.say("已复制")
            }
        }
    }
}

#if os(macOS)
/// 开文件夹用的编辑器：纯文本、源代码两类文件的默认 App 里第一个登记了能开文件夹的（在访达"打开方式 › 全部更改"设过的就是它）。
/// 都开不了文件夹（系统自带的文本编辑、没登记文件夹的 Xcode）时没有。
enum FolderEditor {
    static var app: URL? {
        let folders = Set(NSWorkspace.shared.urlsForApplications(toOpen: .folder))
        return [UTType.plainText, .sourceCode].lazy.compactMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }.first(where: folders.contains)
    }
}

/// 工作目录所在的 git 分支：从目录往上找 `.git`；它是个文件、指向 `worktrees/` 底下的是 worktree（子模块指向 `modules/`，不算）。
/// 不在分支上（分离的 HEAD）是提交的前 7 位。
nonisolated struct GitHead: Equatable {
    let branch: String
    let worktree: Bool

    @concurrent static func read(_ folder: String) async -> GitHead? {
        guard folder.hasPrefix("/") else { return nil }
        var directory = URL(filePath: folder, directoryHint: .isDirectory).standardizedFileURL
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

extension Workspace {
    func open(_ folder: String, with editor: URL) {
        attempt { try await NSWorkspace.shared.open([URL(filePath: folder, directoryHint: .isDirectory)], withApplicationAt: editor, configuration: .init()) }
    }

    /// CuePad 托管着的先歇下（休眠，同会话菜单里那一项），等它停了再在终端里接着：两个进程不同时写一个会话。
    func resumeInTerminal(_ session: SessionState) {
        attempt {
            if session.hosted, session.canEnd {
                let request = try await self.services.end(session)
                if let failure = try await self.services.store.outcome(of: request).failure { throw SendError.notDelivered(failure) }
            }
            try await self.services.agents.resumeInTerminal(session)
        }
    }
}
#endif
