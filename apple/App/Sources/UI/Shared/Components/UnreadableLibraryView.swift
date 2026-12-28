import SwiftUI

struct UnreadableLibraryView: View {
    let failure: LibraryFailure
    let retry: () -> Void
    @Environment(\.palette) private var palette
    @State private var details = false
    @State private var redownload = false
    @State private var setAsideFailed: String?

    private static let margin = Spacing.page

    private static let widest: CGFloat = 520

    var body: some View {
        EmptyState(mascot: .error, title: "无法读取资料库", message: .verbatim(failure.summary(redownload: redownload))) {
            VStack(spacing: Spacing.block) {
                Button { details.toggle() } label: {
                    HStack(spacing: Spacing.glyph) {
                        Text("详情")
                        Chevron(details ? .expand : .forward)
                    }
                    .font(Typography.meta).foregroundStyle(palette.ink2)
                }
                .buttonStyle(PressStyle(.inline))
                .accessibilityValue(details ? "已展开" : "已折叠")
                if details {
                    Text(failure.reason).font(Typography.caption.monospaced()).alwaysSelectable()
                        .multilineTextAlignment(.leading).frame(maxWidth: 420, alignment: .leading)
                }
                #if os(iOS)
                Grid(verticalSpacing: Spacing.block) {
                    if redownload { GridRow { redownloadButton.buttonStyle(EqualButtonStyle(kind: .primary)) } }
                    GridRow { Button("重试", icon: .retry, action: retry).buttonStyle(EqualButtonStyle(kind: redownload ? .secondary : .primary)) }
                    GridRow { ExportDiagnosticsButton(text: failure.diagnostics).buttonStyle(EqualButtonStyle(kind: .secondary)) }
                }
                .fixedSize(horizontal: true, vertical: false)
                #else
                if redownload { redownloadButton.buttonStyle(ControlButtonStyle(kind: .primary)) }
                HStack {
                    Button("重试", icon: .retry, action: retry).buttonStyle(ControlButtonStyle(kind: redownload ? .secondary : .primary))
                    ExportDiagnosticsButton(text: failure.diagnostics).buttonStyle(ControlButtonStyle(kind: .secondary))
                }
                #endif
                if let setAsideFailed {
                    Text(verbatim: setAsideFailed).font(Typography.meta).foregroundStyle(palette.failure)
                        .multilineTextAlignment(.center).alwaysSelectable()
                }
            }
        }
        .task {
            redownload = await failure.redownloadable()
            await DebugHooks.libraryFailureShown()
        }
        .frame(maxWidth: Self.widest)
        .padding(.horizontal, Self.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.desk)
    }
}

extension UnreadableLibraryView {
    private var redownloadButton: some View {
        Button("从 iCloud 重新下载") {
            do {
                try failure.setAside()
                retry()
            } catch {
                setAsideFailed = String(localized: "旧资料库移动失败：\(error.localizedDescription)")
            }
        }
    }
}

#if os(iOS)
private struct EqualButtonStyle: ButtonStyle {
    let kind: ControlButtonStyle.Kind

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(maxWidth: .infinity)
            .modifier(ControlSurface(kind: kind))
            .modifier(PressFeedback(pressed: configuration.isPressed, kind: .control))
    }
}
#endif
