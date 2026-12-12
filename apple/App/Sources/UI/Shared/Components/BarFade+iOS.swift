#if os(iOS)
import SwiftUI

/// 系统导航栏里的页头让开、回来（`FloatingHeader` 的 `hidden`）：整条栏一起淡。
/// 否决过：藏返回钮（`navigationBarBackButtonHidden`、`hidesBackButton`）连带关掉左缘右滑返回；藏整条栏（`toolbarVisibility(.hidden)`）
/// 改安全区、内容跳一下，左缘右滑也跟着停；返回钮的系统玻璃不认 `sharedBackgroundVisibility`，藏不掉，留一块空玻璃。
/// 导航栏是整个栈共用的：这一页走开（推入下一页、返回，含左缘右滑的那一段）就放回不透明，转场取消回来再按 `hidden` 淡回去。
/// 让开不淡到 0（`away`）：透明度正好是 0 的导航栏，系统当它不占位、把它那一截安全区收回去（iOS 27 实测，0.005 就不收），
/// 页的可见区高出一截、滚动位置也被系统挪一下。会话页的页头跟着"贴没贴着最新"让开（`ChatFollow.showsHeader`），贴没贴着又按可见区算：
/// 手指在最新处附近拖时，让开→可见区变高→又算贴着→回来→可见区变矮→又算离开，一次排版里来回翻、永不收敛，主线程卡死到被系统结束（真机 5 次）。
struct BarFade: UIViewControllerRepresentable {
    let hidden: Bool

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) { controller.hidden = hidden }

    final class Controller: UIViewController {
        var hidden = false {
            didSet { if hidden != oldValue { apply(animated: true) } }
        }
        private var onTop = false
        /// 让开时的透明度：不到 0.01 的视图系统不让它接点按（UIView 的文档），点让开的那一条落到内容上；不为 0，见上。
        private static let away: CGFloat = 0.005

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            onTop = true
            apply(animated: false)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            onTop = false
            guard let bar = navigationController?.navigationBar else { return }
            bar.accessibilityElementsHidden = false
            if let coordinator = transitionCoordinator {
                coordinator.animate { _ in bar.alpha = 1 }
            } else {
                bar.alpha = 1
            }
        }

        private func apply(animated: Bool) {
            guard onTop, let bar = navigationController?.navigationBar else { return }
            bar.accessibilityElementsHidden = hidden
            let alpha: CGFloat = hidden ? Self.away : 1
            DebugHooks.barFaded(hidden, navigation: navigationController)
            guard animated else { return bar.alpha = alpha }
            // 回来晚半拍：对话先从它底下让开（`fadesAtPageEnds`），不然头几帧半透明的字压在半透明的钮上
            Motion.Fade.animate(delay: hidden ? 0 : Motion.Fade.yield) { bar.alpha = alpha }
        }
    }
}
#endif
