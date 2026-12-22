import SwiftUI

struct FailureMark: View {
    @Environment(\.palette) private var palette

    var body: some View {
        Image(.failure).foregroundStyle(palette.failure).readerHidden(true)
    }
}

/// 有一句话没送到：说的是那句话，不是会话的状态（那是 `StateDot`）。
struct UndeliveredMark: View {
    @Environment(\.palette) private var palette

    var body: some View { Image(.undelivered).foregroundStyle(palette.failure) }
}
