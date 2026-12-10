#if os(iOS)
import SwiftUI

struct FloatingInput<Content: View>: View {
    let isPresented: Bool
    let close: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(Workspace.self) private var workspace
    @GestureState(resetTransaction: Transaction(animation: Motion.nudge)) private var drag: CGFloat = 0

    private static var dismissDistance: CGFloat { 60 }
    private static var maxWidth: CGFloat { 600 }

    var body: some View {
        ZStack {
            if isPresented {
                Color.clear.contentShape(.rect).ignoresSafeArea()
                    .gesture(DragGesture(minimumDistance: 0).onEnded { _ in dismiss() })
                    .readerHidden(true)
            }
            if workspace.layout == .wide, let sizes = workspace.wideSizes {
                GeometryReader { proxy in
                    card.padding(.top, proxy.size.height * WideMetrics.inputTop)
                        .padding(sizes.mainInsets)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                }
            } else {
                card.frame(maxHeight: .infinity, alignment: .bottom).modifier(KeyboardHold())
            }
        }
        .animation(Motion.fade, value: isPresented)
    }

    @ViewBuilder private var card: some View {
        if isPresented {
            content()
                .frame(maxWidth: Self.maxWidth)
                .padding(.horizontal, Spacing.group).padding(.bottom, Spacing.item)
                .offset(y: drag)
                .gesture(swipeDown)
                .transition(.opacity)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape, dismiss)
        }
    }

    private var swipeDown: some Gesture {
        DragGesture(minimumDistance: 8)
            .updating($drag) { value, drag, _ in drag = max(0, value.translation.height) }
            .onEnded { value in
                if max(value.translation.height, value.predictedEndTranslation.height) > Self.dismissDistance { dismiss() }
            }
    }

    private func dismiss() {
        // 先放下键盘再移走输入框：等它移走后才失去焦点的话，键盘在它淡出之后才开始下落
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        close()
    }
}

#endif
