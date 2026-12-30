import CueStore
import Foundation

extension Workspace {
    func fileDraft(_ file: LibraryFile, text: String?, on host: String) -> FileDraft {
        let key = FileDraftKey(host: host, file: file)
        if let draft = fileDrafts[key] {
            draft.follow(text)
            return draft
        }
        let draft = FileDraft(file, text: text, on: host, workspace: self)
        fileDrafts[key] = draft
        return draft
    }

    func rules(of project: UUID) -> LibraryFile? {
        library?.instruction(.project(project)) == nil ? nil : .instruction(.project(project))
    }

    func draft(of file: LibraryFile, in library: AgentLibrary?) -> FileDraft? {
        library.flatMap { fileDrafts[FileDraftKey(host: $0.hostID, file: file)] }
    }

    func tidy(_ orders: [TidyOrder], in library: AgentLibrary) async {
        guard !orders.isEmpty else { return }
        do {
            if library.hostID == localHost {
                #if os(macOS)
                let done = try await services.library.tidy(orders)
                say(Self.tidied(orders, count: done.count, in: library), next: .undo("整理") { [files = services.library] in try await files.undo(done.undo) })
                #endif
            } else {
                let request = try await services.requestTidy(orders, on: library.hostID)
                try await services.store.outcome(of: request).requireDone()
                say(Self.tidied(orders, count: orders.count, in: library))
            }
        } catch {
            fail(error)
        }
    }

    private static func tidied(_ orders: [TidyOrder], count: Int, in library: AgentLibrary) -> LocalizedStringResource {
        if orders.contains(where: { $0.keep != nil }) { return "已保留这份，其余在废纸篓" }
        let ids = Set(orders.map(\.tidy))
        if library.tidies.contains(where: { ids.contains($0.id) && $0.merges }) { return "已合并" }
        return "已整理 \(count) 项"
    }

    func saveFile(_ edit: LibraryEdit, on host: String) async throws {
        if host == localHost {
            #if os(macOS)
            try await services.library.write(edit)
            #endif
        } else {
            let request = try await services.requestLibraryEdit(edit, title: shownName(of: edit.file), on: host)
            let outcome = try await services.store.outcome(of: request)
            if outcome.reason == ShownText(AgentLibraryError.changedOnMac) { throw AgentLibraryError.changedOnMac }
            try outcome.requireDone()
        }
    }

    /// 发过还没写成的撤回
    func withdraw(_ file: LibraryFile, on host: String) { perform { try await $0.withdrawLibraryEdits(of: file, on: host) } }

    func shownName(of file: LibraryFile) -> String {
        switch file {
        case .skill(let path): (path as NSString).lastPathComponent
        case .instruction(let kind): instructionName(kind)
        case .folder(_, let path): path.lastPart
        }
    }

    func instructionName(_ kind: LibraryInstruction.Kind) -> String {
        switch kind {
        case .global: String(localized: "全局规则")
        case .piSystem: String(localized: "Pi 的系统提示")
        case .project(let id): catalog?.project(id)?.shownName ?? String(localized: "项目规则")
        case .agent(let agent, let file): Dotted(String(localized: "\(agent.name) 的全局规则"), file).visible
        }
    }
}

struct FileDraftKey: Hashable, Codable {
    let host: String
    let file: LibraryFile
}
