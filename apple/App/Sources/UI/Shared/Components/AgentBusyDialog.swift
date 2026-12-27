import CueStore
import SwiftUI

extension View {
    func agentBusyDialog(
        _ session: SessionState?, sleeps: Bool, isPresented: Binding<Bool>, confirm: @escaping @MainActor () -> Void,
        cancel: @escaping @MainActor () -> Void
    ) -> some View {
        let sleepsMessage: LocalizedStringResource = "要休眠会话吗？"
        let staysMessage: LocalizedStringResource = "它的会话还在处理其他任务，会继续运行。"
        let sleepsTitle: LocalizedStringResource = "休眠"
        let staysTitle: LocalizedStringResource = "完成"
        return ask("Agent 正在做这件事", isPresented: isPresented, message: sleeps ? sleepsMessage : staysMessage,
                   button: DialogButton(title: sleeps ? sleepsTitle : staysTitle, action: confirm), cancel: cancel)
    }
}
