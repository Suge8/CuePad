import CueStore
import Foundation

nonisolated enum ProjectFolders {
    struct LaunchPlace: Identifiable, Equatable, Sendable {
        let id: String
        let project: Project
        let host: String?
        let detail: String?
    }

    static func launchPlaces(projects: [Project], bindings: [DirectoryBinding], host: String?, workMac: String?) -> [LaunchPlace] {
        projects.flatMap { project -> [LaunchPlace] in
            let own = bindings.filter { $0.projectID == project.id && (host == nil || $0.hostID == host) }
            guard !own.isEmpty else { return [LaunchPlace(id: project.id.uuidString, project: project, host: host ?? workMac, detail: nil)] }
            return own.map { binding in
                LaunchPlace(id: binding.id.uuidString, project: project, host: binding.hostID, detail: own.count > 1 ? binding.macName : nil)
            }
        }
    }

    struct Candidate: Identifiable, Equatable, Sendable {
        var id: String { "\(hostID)/\(folder)" }
        let hostID: String
        let macName: String
        let folder: String
        let target: FolderSource
        let usedBy: String?
        /// 这个项目正绑着的
        let bound: Bool
    }

    /// 一台 Mac 上能选的
    struct CandidateGroup: Identifiable {
        let id: String
        let name: String?
        let bound: Candidate?
        let others: [Candidate]
    }

    static func candidateGroups(_ candidates: [Candidate]) -> [CandidateGroup] {
        let byHost = Dictionary(grouping: candidates, by: \.hostID)
        return byHost.map { host, items in
            CandidateGroup(id: host, name: byHost.count > 1 ? items.first?.macName : nil, bound: items.first(where: \.bound), others: items.filter { !$0.bound })
        }.sorted { $0.id < $1.id }
    }

    static func candidates(folders: [SessionFolder], bindings: [DirectoryBinding], projects: [Project], for project: UUID?) -> [Candidate] {
        let owners = Dictionary(
            bindings.filter { $0.projectID != project }.compactMap { binding in
                projects.first { $0.id == binding.projectID }.map { ("\(binding.hostID)/\(binding.folder)", $0.shownName) }
            }, uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = [], result: [Candidate] = []
        func add(host: String, macName: String, folder: String, target: FolderSource, usedBy: String? = nil, bound: Bool = false) {
            let key = "\(host)/\(folder)"
            guard seen.insert(key).inserted else { return }
            result.append(Candidate(hostID: host, macName: macName, folder: folder, target: target, usedBy: usedBy ?? owners[key], bound: bound))
        }
        for binding in bindings where binding.projectID == project {
            add(host: binding.hostID, macName: binding.macName, folder: binding.folder, target: .project(binding.projectID), bound: true)
        }
        for item in folders {
            add(
                host: item.hostID, macName: item.macName, folder: item.folder, target: .besideSession(item.sessionID),
                usedBy: item.projectID.flatMap { id in projects.first { $0.id == id && id != project }?.shownName })
        }
        for binding in bindings where binding.projectID != project {
            add(host: binding.hostID, macName: binding.macName, folder: binding.folder, target: .project(binding.projectID))
        }
        return result
    }

    /// 表单里给哪几台 Mac 换了文件夹，`nil` 是不绑定；没动过的不在里面
    typealias Picks = [String: Candidate?]

    /// 这台 Mac 上用哪个：换过的照换的，没换过的照绑着的
    static func folder(on host: String, _ picks: Picks, bound: [DirectoryBinding]) -> String? {
        if let pick = picks[host] { pick?.folder } else { bound.first { $0.hostID == host }?.folder }
    }
}
