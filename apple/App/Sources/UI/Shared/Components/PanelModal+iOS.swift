#if os(iOS)
import SwiftUI

@Observable
final class ModalHost {
    private(set) var modal: Modal?
    private(set) var hole: CGRect?

    func cover(_ entry: Modal, hole: CGRect? = nil) {
        if let modal, modal.token != entry.token { modal.close() }
        MainThreadWatch.shared.action("open panel")
        modal = entry
        self.hole = hole
    }

    func uncover(_ token: UUID) {
        guard modal?.token == token else { return }
        MainThreadWatch.shared.action("close modal")
        modal = nil
        hole = nil
    }

    func reshape(_ token: UUID, hole: CGRect) {
        if modal?.token == token, self.hole != hole { self.hole = hole }
    }

    struct Modal {
        let token: UUID
        let close: ClosePanel
        var inPage = false
    }
}

struct ModalLayers: ViewModifier {
    let host: ModalHost

    func body(content: Content) -> some View {
        content
            .overlay { ModalScrim(modal: host.modal, hole: host.hole) }
            .environment(host)
            .debugExposesModals(host)
    }
}

struct ModalScrim: View {
    let modal: ModalHost.Modal?
    let hole: CGRect?

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            ZStack {
                if let modal {
                    Color.clear
                        .contentShape(Outside(hole: modal.inPage ? hole?.offsetBy(dx: -origin.x, dy: -origin.y) : nil), eoFill: true)
                        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in modal.close() })
                        .overlay { Button("关闭") { modal.close() }.keyboardShortcut(.escape, modifiers: []).opacity(0).readerHidden(true) }
                        .transition(.identity)
                        .readerHidden(true)
                }
            }
        }
        .ignoresSafeArea()
    }

    nonisolated private struct Outside: Shape {
        let hole: CGRect?

        func path(in rect: CGRect) -> Path {
            var path = Path(rect)
            if let hole { path.addRect(hole) }
            return path
        }
    }
}

#endif
