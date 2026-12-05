#if os(iOS)
import SwiftUI

struct ShelfScreen: View {
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        ProjectShelf(paired: sizeClass == .compact)
        .refreshable { await services.syncing.syncNow() }
        .floatingHeader("项目", menu: {
            Button("归档", icon: .archive) { workspace.push(.archive) }
            Button("回收站", icon: .trash) { workspace.push(.trash) }
        }, detail: { HeaderDetail(text: nil) }) { NewProjectButton() }
    }
}
#endif
