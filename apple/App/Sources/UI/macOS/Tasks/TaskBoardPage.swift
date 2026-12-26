#if os(macOS)
import SwiftUI

struct TaskBoardPage: View {
    @Environment(\.headInset) private var inset

    var body: some View { BoardScreen().safeAreaPadding(.top, inset.top) }
}
#endif
