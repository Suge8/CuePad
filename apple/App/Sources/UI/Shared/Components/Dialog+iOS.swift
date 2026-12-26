#if os(iOS)
import SwiftUI

extension View {
    func dialog(
        _ title: LocalizedStringResource, isPresented: Binding<Bool>, message: LocalizedStringResource? = nil, field: DialogField? = nil, buttons: [DialogButton]
    ) -> some View {
        systemDialog { spot in
            if let field {
                spot.alert(Text(title), isPresented: isPresented) {
                    TextField(String(localized: field.prompt), text: field.text)
                    ForEach(buttons) { button in Button(role: button.role, action: button.action) { Text(verbatim: String(localized: button.title)) }.disabled(button.disabled) }
                } message: {
                    if let message { Text(verbatim: String(localized: message)) }
                }
            } else {
                spot.confirmationDialog(Text(title), isPresented: isPresented, titleVisibility: .visible) {
                    ForEach(buttons) { button in Button(role: button.role, action: button.action) { Text(verbatim: String(localized: button.title)) }.disabled(button.disabled) }
                } message: {
                    if let message { Text(verbatim: String(localized: message)) }
                }
            }
        }
    }

    /// 答了才往下走的一问：居中的提示框，带"取消"。系统的动作表在手机上不画"取消"，只能点框外。
    /// `cancel`：没答应就关了。
    func ask(
        _ title: LocalizedStringResource, isPresented: Binding<Bool>, message: LocalizedStringResource? = nil, button: DialogButton,
        cancel: @escaping @MainActor () -> Void
    ) -> some View {
        systemDialog { spot in
            spot.alert(Text(verbatim: String(localized: title)), isPresented: isPresented) {
                Button(role: button.role, action: button.action) { Text(verbatim: String(localized: button.title)) }
                Button("取消", role: .cancel, action: cancel)
            } message: {
                if let message { Text(verbatim: String(localized: message)) }
            }
        }
    }

    func dialog<Item: Identifiable>(
        _ title: LocalizedStringResource, item: Binding<Item?>, message: LocalizedStringResource? = nil, buttons: @escaping (Item) -> [DialogButton]
    ) -> some View {
        systemDialog { spot in
            spot.confirmationDialog(
                Text(verbatim: String(localized: title)), isPresented: Binding { item.wrappedValue != nil } set: { if !$0 { item.wrappedValue = nil } },
                titleVisibility: .visible, presenting: item.wrappedValue
            ) { shown in
                ForEach(buttons(shown)) { button in Button(role: button.role, action: button.action) { Text(verbatim: String(localized: button.title)) }.disabled(button.disabled) }
            } message: { _ in
                if let message { Text(verbatim: String(localized: message)) }
            }
        }
    }

    /// 系统弹窗挂在垫底的一块上，不带根上的墨色（`withPalette`）：SwiftUI 弹出时就把 tint 取成一个死的颜色，开着时系统换了深浅，钮上的字还是旧的。
    private func systemDialog(@ViewBuilder _ dialog: (Color) -> some View) -> some View {
        background { dialog(Color.clear).tint(nil as Color?) }
    }
}
#endif
