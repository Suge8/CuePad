#if os(iOS)
import SwiftUI

struct ProgressScreen: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.headInset) private var inset

    var body: some View {
        if workspace.layout == .wide {
            BoardScreen().safeAreaPadding(.top, Chrome.band + inset.top).navigationTitle(Text("进展"))
        } else {
            BoardScreen()
                .fadesAtPageEnds()
                // 页头只写此刻看的是哪个项目，点开换一个：这一页是"进展"由底栏选中的那格说，页头再写一遍、项目名挤成第二行小字，被说多余
                .floatingHeader(.verbatim(workspace.scopeName), menu: { ProjectScopePicker() }, detail: { HeaderDetail(text: nil) }) { BoardAdd() }
                .background { BoardGround() }
        }
    }
}
#endif
