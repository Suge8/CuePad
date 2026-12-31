import CueStore
import SwiftUI

/// "改名"停用时用系统工具栏按钮而不是提示框：iOS 的提示框不画按钮的停用态，点不了也看不出来。
private struct RenameSheet: View {
    let target: SessionState
    let shown: String
    @Environment(Workspace.self) private var workspace
    @Environment(\.closePanel) private var close
    @State private var name = ""
    @FocusState private var focused: Bool

    private var changed: String? {
        guard let name = SessionRename.clean(name), name != SessionRename.clean(shown) else { return nil }
        return name
    }

    var body: some View {
        content.onAppear {
            name = shown
            focused = true
        }
    }

    private var field: some View {
        Field("会话名", text: $name)
            .labelsHidden()
            .focused($focused)
            .submitLabel(.done)
            .onSubmit(commit)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
    }

    #if os(iOS)
    private var content: some View {
        NavigationStack {
            Form { field.fieldRow() }
                .formStyle(.grouped)
                .navigationTitle("重命名会话")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { close() } }
                    ToolbarItem(placement: .confirmationAction) { Button("重命名", action: commit).disabled(changed == nil) }
                }
        }
        .presentationDetents([.height(180)])
    }
    #else
    private var content: some View {
        VStack(alignment: .leading, spacing: Spacing.block) {
            Text("重命名会话").font(Typography.bodyStrong)
            field.textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { close() }
                Button("重命名", action: commit).keyboardShortcut(.defaultAction).disabled(changed == nil)
            }
        }
        .padding(Spacing.panel)
        .frame(width: 360)
    }
    #endif

    private func commit() {
        guard let name = changed else { return }
        let target = target, workspace = workspace
        workspace.attempt { try await workspace.rename(target, to: name) }
        close()
    }
}

extension View {
    /// 手机上结束的确认是居中的提示框：从菜单里点出来的，没有那颗钮可以指（iPad 上动作表要指向一处）。
    func sessionAsks(_ workspace: Workspace) -> some View { modifier(SessionAsks(workspace: workspace)) }
}

private struct SessionAsks: ViewModifier {
    @Bindable var workspace: Workspace

    func body(content: Content) -> some View {
        content
            .panel(item: renaming) { RenameSheet(target: $0.session, shown: $0.shown) }
            .panel(item: $workspace.login) { LoginPanel(ask: $0) }
            .modifier(CompletionAsks(workspace: workspace, spot: .window))
            .ask(Self.title, isPresented: Binding { ending != nil } set: { if !$0, ending != nil { workspace.sessionAsk = nil } },
                 message: Self.message, button: DialogButton(title: "休眠", action: sleep), cancel: {})
    }

    private static let title: LocalizedStringResource = "Agent 正在工作，要休眠吗？"
    private static let message: LocalizedStringResource = "当前步骤会中断，对话会保留。再发消息即可唤醒"

    private struct Renaming: Identifiable {
        let session: SessionState
        let shown: String
        var id: UUID { session.id }
    }

    private var renaming: Binding<Renaming?> {
        Binding {
            if case .rename(let session, let shown) = workspace.sessionAsk { Renaming(session: session, shown: shown) } else { nil }
        } set: {
            if $0 == nil, case .rename = workspace.sessionAsk { workspace.sessionAsk = nil }
        }
    }

    private var ending: SessionState? { if case .end(let session) = workspace.sessionAsk { session } else { nil } }

    /// 同 `CompletionAsks.confirm`：取的是呈现时那一条
    private var sleep: @MainActor () -> Void {
        guard let ending else { return {} }
        return { [workspace] in Task { await workspace.end(ending) } }
    }
}

extension View {
    func completionAsks(claiming task: UUID?) -> some View {
        #if os(iOS)
        modifier(CompletionClaim(task: task))
        #else
        self
        #endif
    }
}

private struct CompletionClaim: ViewModifier {
    let task: UUID?
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        if let task { content.modifier(CompletionAsks(workspace: workspace, spot: .claim(task))) } else { content }
    }
}

private struct CompletionAsks: ViewModifier {
    enum Spot: Equatable { case window, claim(UUID) }

    let workspace: Workspace
    let spot: Spot
    @PageActive private var active
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .agentBusyDialog(
                busy?.session, sleeps: busy?.sleeps ?? true, isPresented: asking { if case .agent = $0 { true } else { false } },
                confirm: confirm, cancel: workspace.declineDrop)
            .ask(.verbatim(TaskCopy.openSubtasks(steps)), isPresented: asking { if case .steps = $0 { true } else { false } },
                 button: DialogButton(title: "全部完成", action: confirm), cancel: workspace.declineDrop)
            .ask(removal?.state == .known(.waitingForUser) ? "Agent 在等你回答" : "Agent 正在做这件事", isPresented: asking { if case .trash = $0 { true } else { false } },
                 message: "删除后会停止工作。撤销只恢复任务，不恢复工作",
                 button: DialogButton(title: "删除", role: .destructive, action: confirm), cancel: workspace.declineDrop)
            // 藏着的页、藏着的一面里也有同一件任务：由它们弹的话，框没有一处可指
            .onChange(of: active, initial: true) { claim(active) }
            .onDisappear {
                claim(false)
                if spot != .window, mine != nil { workspace.sessionAsk = nil }
            }
    }

    private func claim(_ claims: Bool) {
        guard case .claim(let task) = spot else { return }
        var claimers = workspace.completionClaims[task, default: []]
        claimers.removeAll { $0 == token }
        if claims { claimers.append(token) }
        workspace.completionClaims[task] = claimers.isEmpty ? nil : claimers
    }

    private var mine: CompletionAsk? {
        guard case .complete(let ask, let claimer, _) = workspace.sessionAsk else { return nil }
        return claimer == (spot == .window ? nil : token) ? ask : nil
    }

    private var busy: (session: SessionState, sleeps: Bool)? { if case .agent(let session, let sleeps) = mine { (session, sleeps) } else { nil } }
    private var removal: SessionState? { if case .trash(let session) = mine { session } else { nil } }
    private var steps: TaskProgress? { if case .steps(let progress) = mine { progress } else { nil } }

    private func asking(_ kind: @escaping (CompletionAsk) -> Bool) -> Binding<Bool> {
        Binding { mine.map(kind) ?? false } set: { if !$0, mine.map(kind) == true { workspace.sessionAsk = nil } }
    }

    /// 取的是呈现时那一问的：按下时框可能已先收起、`sessionAsk` 已清。
    private var confirm: @MainActor () -> Void {
        guard mine != nil, case .complete(_, _, let proceed) = workspace.sessionAsk else { return {} }
        return { [workspace] in workspace.answer(proceed) }
    }
}
