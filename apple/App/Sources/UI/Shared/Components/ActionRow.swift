import SwiftUI

/// 卡上并排的几颗带字的钮：放得下排一行，放不下一颗一行往下排，钮里的字不折行、不被挤窄（英文的钮比中文长一截，手机上两颗就放不下）。
/// `lead`：排成一行时靠左，与其余的分在两头。
struct ActionRow<Lead: View, Content: View>: View {
    @ViewBuilder let lead: Lead
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if Lead.self == EmptyView.self {
                HStack(spacing: Spacing.item) { content }.fixedSize()
            } else {
                HStack(spacing: Spacing.item) {
                    lead
                    Spacer(minLength: Spacing.item)
                    content
                }
            }
            VStack(alignment: .leading, spacing: Spacing.item) {
                lead
                content
            }
            // 钮的高只有下限，不按字要的高排就被压回下限，大字号的字被切掉一截
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension ActionRow where Lead == EmptyView {
    init(@ViewBuilder content: () -> Content) { self.init(lead: { EmptyView() }, content: content) }
}
