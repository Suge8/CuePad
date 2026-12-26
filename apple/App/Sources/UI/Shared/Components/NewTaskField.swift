import CueStore
import SwiftUI

struct NewTaskField: View {
    let project: UUID?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @State private var text = ""
    /// 点过这一行：之前只画图标与提示字，不建系统输入框——这一行常常不用，而打开任务气泡那一帧不建它少 5%～9% 的指令（实测）。
    @State private var writing = false
    @FocusState private var focused: Bool

    private let prompt = String(localized: "添加任务")

    var body: some View {
        HStack(spacing: TaskMetrics.columnGap) {
            if writing {
                glyph.allowsHitTesting(false)
                field
            } else {
                Button {
                    releaseKeyboard()
                    writing = true
                } label: {
                    HStack(spacing: TaskMetrics.columnGap) {
                        glyph
                        Text(prompt).font(Typography.body).foregroundStyle(palette.ink3).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: TaskMetrics.rowHeight)
                    .contentShape(.rect)
                }
                .buttonStyle(.row)
                .accessibilityLabel(prompt)
            }
        }
        .frame(minHeight: TaskMetrics.rowHeight)
        .fieldArea(enabled: writing)
        #if os(macOS)
        .resignsFocusOnOutsideClick(focused)
        #endif
    }

    private var field: some View {
        Field(.verbatim(prompt), text: $text).textFieldStyle(.plain)
            .font(Typography.body)
            .submitLabel(.done)
            .accessibilityLabel(prompt)
            .focused($focused)
            .onSubmit(add)
            .onChange(of: focused) { if !focused, text.trimmingCharacters(in: .whitespaces).isEmpty { writing = false } }
            .task {
                // 换成输入框的那一帧还没进窗口的响应链：下一帧再接键盘
                await NextFrame.wait()
                focused = true
            }
    }

    private var glyph: some View {
        Image(.add).font(Glyph.small).foregroundStyle(palette.ink2).readerHidden(true)
            .frame(width: TaskMetrics.ringColumn)
    }

    private func add() {
        let content = text.trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty else { return }
        text = ""
        let project = project ?? Project.defaultID
        workspace.attempt { _ = try await workspace.createTask(content, in: project) }
    }
}

/// 点了才换成输入框的那一下先让窗口交出键盘：别的输入框（Mac 的"随手记"是 AppKit 文字区）还拿着键盘时，
/// SwiftUI 接不过来，焦点停在窗口上、打的字没处去（真实点按实测）。
private func releaseKeyboard() {
    #if os(macOS)
    NSApp.keyWindow?.makeFirstResponder(nil)
    #endif
}
