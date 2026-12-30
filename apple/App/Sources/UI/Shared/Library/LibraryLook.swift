import CueStore
import SwiftUI

extension Workspace {
    func fact(of tidy: LibraryTidy, in library: AgentLibrary) -> TidyFact {
        switch tidy.kind {
        case .stray(let moves):
            return TidyFact(
                problem: String(localized: "\(moves.count) 个技能未共用"),
                plan: String(localized: "整理后所有 Agent 都能用：\(Self.listed(moves.map(\.skill.name)))"))
        case .unlinked(let agent, let skills):
            return TidyFact(
                problem: String(localized: "\(skills.count) 个技能 \(agent.name) 读不到"),
                plan: String(localized: "整理后可用：\(Self.listed(skills.map(\.name)))"))
        case .empty(let directories):
            return TidyFact(
                problem: String(localized: "\(directories.count) 个空文件夹"),
                plan: String(localized: "整理后移到废纸篓：\(Self.listed(directories.map(library.shown)))"))
        case .globalInstructions:
            guard let global = library.instruction(.global), global.hash != nil else {
                return TidyFact(
                    problem: String(localized: "没有共用的全局规则"),
                    plan: String(localized: "整理后所有 Agent 共用 \(tidy.writers.named) 的规则"))
            }
            let unseen = library.unseen(global)
            let agents = AgentKind.allCases.filter { tidy.writers.contains($0) || unseen.contains($0) }
            return TidyFact(
                problem: String(localized: "\(agents.named) 未使用全局规则"),
                plan: tidy.writers.isEmpty
                    ? String(localized: "整理后使用全局规则")
                    : String(localized: "内容相同，整理后改用全局规则"))
        case .projectClaude(let project, _):
            return TidyFact(
                problem: String(localized: "Claude Code 读不到「\(projectName(project))」的项目规则"),
                plan: String(localized: "整理后可用，会增加一个 CLAUDE.md"))
        case .duplicate(let name, _):
            return TidyFact(problem: name, plan: "")
        }
    }

    private static func listed(_ names: [String]) -> String {
        let shown = names.prefix(3).joined(separator: String(localized: "、"))
        return names.count > 3 ? String(localized: "\(shown) 等 \(names.count) 个") : shown
    }

    func fileTitle(_ file: LibraryFile, in library: AgentLibrary?) -> String {
        switch file {
        case .skill(let path): library?.skill(at: path).map { scopeName($0.scope) } ?? ""
        case .instruction(let kind): instructionName(kind)
        case .folder(_, let path): path.lastPart
        }
    }

    func scopeName(_ scope: LibraryScope) -> String {
        switch scope {
        case .global: String(localized: "全局")
        case .project(let id): projectName(id)
        }
    }

    func projectName(_ id: UUID) -> String { catalog?.project(id)?.shownName ?? String(localized: "项目") }

    func copyName(_ copy: SkillEntry, among copies: [SkillEntry]) -> String {
        let scope = scopeName(copy.scope)
        guard copies.filter({ $0.scope == copy.scope }).count > 1 else { return scope }
        let parts = copy.path.split(separator: "/")
        guard let skills = parts.lastIndex(where: { $0 == "skills" || $0 == "skill" }), skills > 0 else { return scope }
        return Dotted(scope, String(parts[skills - 1])).visible
    }

    func replacementName(_ origin: InstructionSource.Origin) -> String {
        origin == .piSystem ? String(localized: "Pi 的系统提示") : String(localized: "Codex 的自定提示词")
    }
}

struct TidyFact: Equatable {
    let problem: String
    let plan: String
}

extension LibraryTidy {
    var icon: Icon {
        switch kind {
        case .stray: .folder
        case .unlinked, .globalInstructions, .projectClaude: .link
        case .empty: .unbindFolder
        case .duplicate: .duplicate
        }
    }
}

extension AgentLibrary {
    var selfManagedNote: String? {
        selfManaged.isEmpty ? nil : String(localized: "另有 \(selfManaged.map(\.title).formatted(.list(type: .and)))，不会改动")
    }
}

extension SelfManagedSkills {
    var title: String {
        agent == .claudeCode ? String(localized: "Claude Code 从 claude.ai 同步的 \(count) 个") : String(localized: "\(agent.name) 自带的 \(count) 个")
    }
}

nonisolated struct SkillGroups {
    struct Category {
        let name: String
        let skills: [LibrarySkill]
    }

    struct ProjectSkills: Identifiable {
        let project: UUID
        let skills: [LibrarySkill]
        var id: UUID { project }
    }

    let global: [Category]
    let projects: [ProjectSkills]

    init(_ library: AgentLibrary, order: [UUID]) {
        let global = library.skills(in: .global)
        let named = Dictionary(grouping: global.filter { !$0.group.isEmpty }, by: \.group).sorted { $0.key < $1.key }
        let loose = global.filter(\.group.isEmpty)
        self.global = named.map { Category(name: $0.key, skills: $0.value) } + (loose.isEmpty ? [] : [Category(name: "", skills: loose)])
        var byProject: [UUID: [LibrarySkill]] = [:]
        for skill in library.skills { if case .project(let id) = skill.scope { byProject[id, default: []].append(skill) } }
        let ranked = order.filter { byProject[$0] != nil } + byProject.keys.filter { !order.contains($0) }.sorted { $0.uuidString < $1.uuidString }
        projects = ranked.map { ProjectSkills(project: $0, skills: byProject[$0] ?? []) }
    }
}

struct UnseenMarks: View {
    let agents: [AgentKind]
    let unseen: [AgentKind]
    @Environment(\.palette) private var palette

    private static let width: CGFloat = 18
    private static let mark: CGFloat = 12

    var body: some View {
        HStack(spacing: 0) {
            ForEach(agents.filter(unseen.contains), id: \.self) { kind in
                StruckBrandMark(mark: kind.mark, size: Self.mark).foregroundStyle(palette.ink3).frame(width: Self.width)
                    .help(String(localized: "\(kind.name) 读不到"))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "\(unseen.named) 读不到"))
    }
}
