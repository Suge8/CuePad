#if os(iOS)
import CueStore
import SwiftUI

/// 给项目挑文件夹，一台 Mac 上挑一个；挑了先记在表单里，保存时才换。
struct FolderCandidateList: View {
    let project: UUID?
    @Binding var picks: ProjectFolders.Picks
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [ProjectFolders.Candidate]?
    @State private var query = ""

    private var words: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        List {
            Group {
                ForEach(ProjectFolders.candidateGroups((candidates ?? []).filter { words.isEmpty || $0.folder.localizedStandardContains(words) })) { group in
                    let folder = ProjectFolders.folder(on: group.id, picks, bound: workspace.bindings(of: project))
                    Section(group.name ?? "") {
                        if let bound = group.bound { row(bound.folder, chosen: folder == bound.folder) { pick(bound, in: group) } }
                        if words.isEmpty { row(String(localized: "不绑定"), icon: .unbindFolder, chosen: folder == nil) { pick(nil, in: group) } }
                        ForEach(group.others) { candidate in
                            row(candidate.folder, usedBy: candidate.usedBy, chosen: folder == candidate.folder) { pick(candidate, in: group) }
                        }
                    }
                }
                Section {
                    EmptyView()
                } footer: {
                    Text(verbatim: candidates?.isEmpty == true
                        ? String(localized: "没有可选的文件夹。请先在 Mac 上给项目绑定，或在那个文件夹里运行一次 Agent。")
                        : String(localized: "这里只列出在 Mac 上运行过 Agent 的文件夹，其他文件夹请在 Mac 上绑定。"))
                }
            }
            .listRowBackground(palette.paper)
        }
        .deskBackground()
        .navigationTitle("文件夹")
        .searchable(text: $query, prompt: "搜索文件夹")
        // 搜索框是系统的玻璃，垫不了纸色（`GlassSurface`）：底边用系统的硬边缘效果把滚到它后面的行压下去，候选的名字不与占位字叠着
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .observing(services.store, id: project, into: $candidates, onError: workspace.fail) {
            [project] store in
            ProjectFolders.candidates(
                folders: try store.sessionFolders(), bindings: try store.directoryBindings(), projects: try store.projects(), for: project)
        }
    }

    /// 挑回正绑着的，就是没动过
    private func pick(_ candidate: ProjectFolders.Candidate?, in group: ProjectFolders.CandidateGroup) {
        if candidate == group.bound { picks.removeValue(forKey: group.id) } else { picks.updateValue(candidate, forKey: group.id) }
        dismiss()
    }

    private func row(_ name: String, icon: Icon = .folder, usedBy: String? = nil, chosen: Bool, pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            HStack(spacing: Spacing.item) {
                Image(icon).foregroundStyle(palette.ink3)
                Text(verbatim: name).foregroundStyle(palette.ink).lineLimit(1)
                Spacer(minLength: Spacing.item)
                if chosen { Image(.checked).foregroundStyle(palette.ink) } else if let usedBy { Text("已绑定「\(usedBy)」").font(Typography.meta).foregroundStyle(palette.ink3).lineLimit(1) }
            }
            .contentShape(.rect)
        }
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
#endif
