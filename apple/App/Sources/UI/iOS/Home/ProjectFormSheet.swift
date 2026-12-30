#if os(iOS)
import CueStore
import SwiftUI

struct ProjectFormSheet: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var draft: ProjectDraft
    @State private var picks: ProjectFolders.Picks = [:]

    init(_ request: ProjectFormRequest) {
        _draft = State(initialValue: ProjectDraft(request))
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        Field(.verbatim(ProjectDraft.namePrompt), text: $draft.name).submitLabel(.done).onSubmit(save).fieldRow()
                    }
                    Section("图标与颜色") { ProjectStylePicker(icon: $draft.icon, color: $draft.color, cell: 44) }
                    Section {
                        NavigationLink { FolderCandidateList(project: draft.project?.id, picks: $picks) } label: { LabeledContent("文件夹", value: folder) }
                    }
                }
                .listRowBackground(palette.paper)
            }
            .deskBackground()
            .navigationTitle(draft.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(draft.confirm, action: save)
                        .disabled(!draft.canSave)
                }
            }
        }
        .presentationDetents([.large])
    }

    private var folder: String {
        let bound = workspace.bindings(of: draft.project?.id)
        let names = Set(Set(bound.map(\.hostID)).union(picks.keys).compactMap { ProjectFolders.folder(on: $0, picks, bound: bound) })
        return names.isEmpty ? String(localized: "不绑定") : names.sorted().formatted(.list(type: .and))
    }

    private func save() {
        let picks = picks, name = draft.trimmedName
        let saved = draft.save(in: workspace) { id in
            for (host, folder) in picks {
                try await workspace.requestFolder(BindRequest(project: id, folder: folder?.target), title: name, on: host)
                workspace.say(folder.map { "已绑定「\($0.folder)」" } ?? "已解除绑定")
            }
        }
        if saved { dismiss() }
    }
}
#endif
