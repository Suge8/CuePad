import SwiftUI

/// 卡上并排的几颗带字的钮：放得下排一行，放不下一颗一行往下排，钮里的字不折行、不被挤窄（英文的钮比中文长一截，手机上两颗就放不下）。
struct ActionRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.item) { content }.fixedSize()
            VStack(alignment: .leading, spacing: Spacing.item) { content }
        }
    }
}
