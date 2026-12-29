#if os(macOS)
import SwiftUI

struct ArchivePage: View {
    var body: some View {
        ArchiveWall()
            .safeAreaPadding(.top, Bars.contentGap)
            .underGlass()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
#endif
