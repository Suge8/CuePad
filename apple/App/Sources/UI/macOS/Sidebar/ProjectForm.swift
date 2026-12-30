#if os(macOS)
import CueStore
import SwiftUI

enum ProjectDirectory {
    static func pick() async -> String? {
        await FilePicker.folder(message: "选择这个项目的文件夹，在其中运行的 Agent 会话会归到这个项目，新会话也开在这里")?
            .path(percentEncoded: false)
    }
}

struct ProjectForm: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.closePanel) private var close
    @Environment(\.palette) private var palette
    @State private var draft: ProjectDraft
    /// 外层是换没换过，里层是换成哪个（`nil` 是不绑定）
    @State private var picked: String??

    init(_ request: ProjectFormRequest) {
        _draft = State(initialValue: ProjectDraft(request))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.block) {
            Text(draft.title).font(Typography.bodyStrong).foregroundStyle(palette.ink)
            field(ProjectDraft.namePrompt, text: $draft.name)
            ProjectStylePicker(icon: $draft.icon, color: $draft.color, cell: 30)
            folderRow
            HStack(spacing: Spacing.item) {
                Spacer()
                Button("取消", role: .cancel) { close() }
                    .buttonStyle(ControlButtonStyle(kind: .quiet, size: .compact))
                Button(draft.confirm, action: save)
                    .buttonStyle(ControlButtonStyle(kind: .primary, size: .compact))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.canSave)
            }
        }
        .padding(Spacing.panel)
        .frame(width: 340)
    }

    private func field(_ prompt: String, text: Binding<String>) -> some View {
        Field(.verbatim(prompt), text: text)
            .textFieldStyle(.plain).font(Typography.body).foregroundStyle(palette.ink)
            .padding(.horizontal, Spacing.inset)
            .frame(height: ControlSize.regular.height)
            .panelFieldSurface()
            .onSubmit(save)
    }

    private var folderRow: some View {
        let folder = picked ?? draft.project.flatMap { workspace.catalog?.directories[$0.id] }
        return HStack(spacing: Spacing.item) {
            Label("文件夹", icon: .folder).foregroundStyle(palette.ink2)
            Spacer()
            Button(folder.map { .verbatim(URL(filePath: $0).lastPathComponent) } ?? "选择…") { Task { if let path = await ProjectDirectory.pick() { picked = path } } }
                .buttonStyle(ControlButtonStyle(size: .compact)).help(folder.map(UserHome.shown) ?? "")
            if folder != nil {
                Button("解除绑定", icon: .clear) { picked = .some(nil) }
                    .labelStyle(.iconOnly).buttonStyle(PressStyle(.inline)).foregroundStyle(palette.ink2)
            }
        }
    }

    private func save() {
        let picked = picked, isNew = draft.project == nil
        let saved = draft.save(in: workspace) { id in
            if let picked { try await workspace.services.store.setDirectory(picked, for: id) }
            if isNew { workspace.show(.project(id)) }
        }
        if saved { close() }
    }
}
#endif
