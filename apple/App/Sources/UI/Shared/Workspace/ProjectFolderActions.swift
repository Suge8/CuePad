import CueStore
import Foundation

extension Workspace {
    var localHost: String? {
        #if os(macOS)
        services.hostID
        #else
        nil
        #endif
    }

    var launchPlaces: [ProjectFolders.LaunchPlace] {
        ProjectFolders.launchPlaces(
            projects: catalog?.projects ?? [], bindings: catalog?.bindings ?? [], host: localHost, workMac: catalog?.workMac?.hostID)
    }

    /// 知道别处的那台 Mac 不在（睡了、退出了、断了电）
    func isOff(_ host: String) -> Bool { services.speech.seesPresence(of: host) && catalog?.offMacs.contains(host) == true }

    func bindings(of project: UUID?) -> [DirectoryBinding] { catalog?.bindings.filter { $0.projectID == project } ?? [] }

    #if os(macOS)
    /// 没有文件夹的项目，开工时建在哪
    func pendingFolder(of project: Project) -> String {
        UserHome.shown(services.workspaces.directory(for: project).path(percentEncoded: false))
    }
    #endif

    func requestFolder(_ bind: BindRequest, title: String, on host: String) async throws {
        let request = try await services.requestBind(bind, title: title, on: host)
        try await services.store.outcome(of: request).requireDone()
    }
}
