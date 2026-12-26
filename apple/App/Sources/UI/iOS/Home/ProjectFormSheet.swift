#if os(iOS)
import CueStore
import SwiftUI

struct ProjectFormSheet: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var draft: ProjectDraft
    @State private var folder: ProjectFolders.Candidate?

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
                    if draft.project == nil {
                        Section {
                            NavigationLink {
                                FolderCandidateList(project: nil, closesOnChoose: true) { folder = $0 }.navigationTitle("文件夹")
                            } label: {
                                LabeledContent("文件夹（可不选）", value: folder?.folder ?? "")
                            }
                            if folder != nil { Button("不绑了", role: .destructive) { folder = nil } }
                        }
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

    private func save() {
        let folder = folder, name = draft.trimmedName
        let saved = draft.save(in: workspace) { id in
            if let folder { try await workspace.requestFolder(BindRequest(project: id, folder: folder.target), title: name, on: folder.hostID) }
        }
        if saved { dismiss() }
    }
}
#endif
