import SwiftUI

/// 开源许可：打开随包的 THIRD-PARTY-NOTICES.md（仓库根那份是唯一来源，工程把它拷进 App 的资源）。
struct LicensesRow: View {
    @State private var showing = false

    var body: some View {
        SettingRow(title: "开源许可") {
            Button("查看") { showing = true }
                .settingAction()
                .panel(isPresented: $showing) { LicensesPanel() }
        }
    }
}

private struct LicensesPanel: View {
    #if os(iOS)
    @Environment(\.palette) private var palette
    @Environment(\.closePanel) private var close
    #endif

    private static let notices = Bundle.main.url(forResource: "THIRD-PARTY-NOTICES", withExtension: "md")!
    private static let title = String(localized: "开源许可")

    private var document: some View { PreviewMarkdown(file: Self.notices) }

    #if os(iOS)
    var body: some View {
        NavigationStack {
            document
                .background(palette.desk)
                .navigationTitle(Self.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭", icon: .close, role: .cancel) { close() } } }
        }
    }
    #else
    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(Self.title)
            document
        }
        .padding(.top, Spacing.block)
        .frame(width: PreviewContent.measure).frame(maxHeight: 640)
    }
    #endif
}
