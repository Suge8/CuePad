#if os(iOS)
import UIKit

/// 页里只借一下 UIKit 的控制器（占住底栏的高、淡导航栏、弹系统分享）都从这里来：系统会挑中窗口里任意一个子控制器来问状态栏的深浅，
/// 它们自己没有主意，转答上一层的（一摞导航栈或窗口的根，`StatusBarInk` 都给了）；不转答的替整屏答了默认值。
class PagePart: UIViewController {
    override var preferredStatusBarStyle: UIStatusBarStyle { parent?.preferredStatusBarStyle ?? .default }
}
#endif
