#if os(macOS)
import AppKit
import SwiftUI

struct MainRoot: View {
    let workspace: Workspace
    @Environment(AppServices.self) private var services

    var body: some View {
        content
            .modifier(CueRelayStage(workspace: workspace))
            // 调试画面盖的那一层也在 PaletteProvider 里面：配色与验收开关（`-CuePadReduceMotion` 这些）从那里传下去，挂在外面它们收不到
            .debugScene(workspace)
            .modifier(PaletteProvider())
            .onChange(of: services.settings.theme, initial: true) { _, theme in
                NSApp.appearance = switch theme {
                case .system: nil
                case .light: NSAppearance(named: .aqua)
                case .dark: NSAppearance(named: .darkAqua)
                }
            }
            .cueOpening()
            .pageActive(!services.viewer.covered)
    }

    private var content: some View {
        MainWindow(workspace: workspace).debugStage(workspace)
    }
}
#endif
