import QuartzCore
import SwiftUI

/// 动效 token：App 与扩展、SwiftUI 与渲染端（Core Animation）同一份，按用途分，调用处只说是哪一种，不另写曲线与时长。
/// 动效告诉用户东西去了哪：位置与尺寸用无回弹的弹簧（Apple 自 iOS 17 的默认：按时长与回弹描述，从当前呈现值继续、天然可打断，
/// 回弹 0 是"最通用"的那种，WWDC23 Animate with springs），时长随距离：小位移 `nudge`，远距离 `travel`；
/// 终点时刻有别的事要接着做、或滚动这类收尾不许拖尾巴的，用定长的 `glide`：对话里会推着气泡走的都是（滑动、折叠、步骤详情、回复框收放），整段一条曲线；
/// 不挪位置的出现消失、换色、悬停只淡（`fade`）。
/// 回弹只给松手（`release`）：释放本身是手势的收尾，带一点回弹像纸被放开时弹回来；菜单、面板、卡片的出现不弹。
/// 常驻的循环（`LoopLayer`）、头像的常驻与一次性动作（`CueLineRigView`）与 Cue 和会话之间的接力（`CueRelayStage`）是编排，节奏与曲线在它们自己那里，不在这套里；
/// 头像换拍的弹簧与淡入淡出用这里的。
/// 减弱动态效果由这里自己看（`reduced`），调用处不传：挪动的几种（`nudge`、`travel`、`glide`、`curtain`）那时是 nil，直接到终态——一个动画事务里
/// 分不出只淡不挪，换曲线照样插值；要改成淡的写 `Motion.nudge ?? Motion.fade`。因此每次现取，不存进 `static let`。
/// 不隔离：iOS 上转场的效果在渲染线程上求值（`boardFlight`）。
nonisolated enum Motion {
    @MainActor static var reduced: Bool { ReduceMotion.shared.isOn }

    @MainActor static var nudge: Animation? { spatial(.spring(Spring.nudge)) }
    @MainActor static func nudge(velocity: Double) -> Animation? { spatial(.interpolatingSpring(Spring.nudge, initialVelocity: velocity)) }
    @MainActor static var travel: Animation? { spatial(.spring(Spring.travel)) }
    @MainActor static func travel(velocity: Double) -> Animation? { spatial(.interpolatingSpring(Spring.travel, initialVelocity: velocity)) }
    /// 定长的挪动：滚到某处、渲染端的平移与缩放（`ContentLift`、飞行 `Flight`：Mac 预览的飞出飞回、宽屏灵感卡长成编辑器，Mac 预览的缩放）。弹簧最后一两像素的尾巴要再画两百多毫秒，
    /// 正压在接着来的那几次更新上；预览飞完要接着落内容、新说的一句要等对话让开再淡入，都按它的终点排。曲线是标准的缓入缓出（Material 2 standard）：
    /// 起步不急（旧的 (0.2, 0, 0, 1) 前 50ms 走掉一半，远一点就是一跳），收尾柔。对话里跳到某处按路远近走久一点（`Glide.duration(screens:)`）。
    @MainActor static var glide: Animation? { spatial(Glide.animation(over: Glide.duration)) }
    static let fade = Animation.easeOut(duration: Fade.duration)
    static let yield = Animation.easeOut(duration: Fade.yield)
    static let press = Animation.spring(duration: 0.12)
    static let release = Animation.spring(duration: 0.3, bounce: 0.15)

    @MainActor static var pop: AnyTransition { spatial(.scale(scale: 0.9).combined(with: .opacity)) }

    /// 不挪位置的出现消失，配位置动画（`nudge`、`travel`）的容器。
    @MainActor static var appear: AnyTransition { spatial(.opacity) }

    /// 浮层（手机的气泡、提示条）出现只升一小段、淡入，不缩放：缩放时字每帧按新大小重新栅格化，开合的主线程三成在重画字（Instruments 实测）。
    /// 从触发处长开的（Mac 的搜索与新建输入框、Mac 与 iPad 宽屏的气泡）长的是外形、字不动（`Growth`）；手机的气泡照这里。
    @MainActor static func surface(from edge: VerticalEdge) -> AnyTransition {
        spatial(.offset(y: edge == .top ? -Surface.shift : Surface.shift).combined(with: .opacity))
    }

    nonisolated enum Surface {
        static let shift: CGFloat = 8
    }

    nonisolated enum Turn {
        static let distance: CGFloat = 28
        static func offset(_ edge: HorizontalEdge) -> CGFloat { edge == .leading ? -distance : distance }
        /// 到位几成时露出几成：过半才露。来的与走的到位之和是一，所以任何一刻只露一页，字不叠成重影，中途反向也是。
        static func opacity(_ progress: CGFloat) -> CGFloat { max(0, 2 * progress - 1) }
        /// 到位几成时占几成宽：露出来之前先让足。走的退干净之前也一直占满。
        static func room(_ progress: CGFloat) -> CGFloat { min(1, 2 * progress) }
    }

    /// 手指拉着走到全程的几成、每秒还走几成时松手，落不落到那一头：照这股劲再走一小会儿过了半就落。
    static func lands(_ part: CGFloat, speed: CGFloat) -> Bool { part + speed * 0.2 > 0.5 }

    /// 位置、尺寸、旋转的动画；减弱动态效果时没有。
    @MainActor static func spatial(_ animation: Animation) -> Animation? { reduced ? nil : animation }

    /// 带位移、缩放的出现消失；减弱动态效果时只淡，淡入淡出自带 `fade`：位置动画是 nil 的事务里，光写 `.opacity` 会跟着直接到位。
    @MainActor static func spatial(_ transition: AnyTransition) -> AnyTransition { reduced ? .opacity.animation(fade) : transition }
}

extension Motion {
    nonisolated enum Spring {
        static let nudge = SwiftUI.Spring(duration: 0.25)
        static let travel = SwiftUI.Spring(duration: 0.4)
    }

    nonisolated enum Glide {
        static let duration: TimeInterval = 0.28
        /// 飞行的纸上换一份内容（`Flight` 的第二份）：这一趟的几成到几成之间，走的那份先淡掉、来的那份后淡出来，头尾各自停着。
        /// 两段错开又搭着一点：同时露着时各自不过一成，认不出是两份；纸上的字合起来不低于两成，不空。
        static let turnOut: ClosedRange<Double> = 0.2...0.45
        static let turnIn: ClosedRange<Double> = 0.4...0.65
        fileprivate static let curve: (Double, Double, Double, Double) = (0.4, 0, 0.2, 1)
        static var timing: CAMediaTimingFunction {
            CAMediaTimingFunction(controlPoints: Float(curve.0), Float(curve.1), Float(curve.2), Float(curve.3))
        }
        static func animation(over duration: TimeInterval) -> Animation { .timingCurve(curve.0, curve.1, curve.2, curve.3, duration: duration) }

        /// 对话里一趟最多画出这么几屏的路，再远的中间一段在走得最快时略过（`ContentLift.travel`）：几十屏在半秒里滑完只剩一片糊，还要把一路上没排过的都排出来。
        static let reach: CGFloat = 1.6
        /// 同一条曲线，几行的路走 `duration`，越远越久，满 `reach` 屏到半秒。
        static func duration(screens: CGFloat) -> TimeInterval { duration + 0.22 * min(1, screens / reach) }
        /// 高刷屏上整屏的字在跑，60 帧看得出一格一格。iPhone 还要 Info.plist 里的 `CADisableMinimumFrameDurationOnPhone`，没有它系统封在 60；Mac 不看这个，一直按屏幕的走。
        static let frames = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        /// 同一条曲线：几成时间走完几成路，与反过来
        static let path = UnitCurve.bezier(startControlPoint: UnitPoint(x: curve.0, y: curve.1), endControlPoint: UnitPoint(x: curve.2, y: curve.3))
        static func time(passing part: Double) -> Double { path.inverse.value(at: part) }
        /// 走得最快的那一刻走完了几成
        static let fastest = path.value(at: stride(from: 0, through: 1, by: 0.01).max { path.velocity(at: $0) < path.velocity(at: $1) } ?? 0)
    }

    /// 进展页第一张卡来时，空库那片云海整片沉下去（`BoardBlank`）：一辈子一次的一幕，比挪一张卡慢，看得清它往哪去。
    @MainActor static var curtain: Animation? { spatial(.spring(duration: 0.7)) }

    /// 出字（`RevealClock`）：平时一秒 `pace` 个字；积压多了提速，在 `catchUp` 秒内追平。手机上回答整段一次到，追平给得宽些，不一闪而过。
    /// 每个字落下后 `develop` 秒显影完：短于 0.4 秒几乎看不出，长于 0.6 秒带色的尾巴拖得太长。
    /// 追得快时同时在显影的不超过 `front` 个字（每个字显影得更快）：一次几百个字半显半隐是一片发灰的字，笔尖跑在空白里。
    nonisolated enum Reveal {
        static let pace = 45.0
        #if os(macOS)
        static let catchUp = 0.8
        #else
        static let catchUp = 2.5
        #endif
        static let develop = 0.4
        static let front = 40.0
        static let penFade = 0.45
        /// 出到新的一段，隔这么久才往下排一次，一次排到下一次之前会出到的地方。代码一行就是一段，追字时一秒五十多行：行行都把整栏重排一遍的话，
        /// 一段四十行的代码把主线程顶满一秒。再长就看得出一顿一顿：长高的那一截由整段上滑（`Glide`）接上，隔 0.1 秒几段叠成匀速，隔 0.2 秒忽快忽慢（0.3–1.9 倍）。
        static let step = 0.1
    }

    /// 发出的那句从输入框飞进对话（`SendFlight`）：与对话让开的那一下同一条曲线；竖着走得比横着快，走出一道先升后靠右的弧；气泡的底在路上长出来。
    /// 气泡 `wait` 内没排出来（没写进库、不在这一页）就原地淡掉。
    nonisolated enum Send {
        static let lift = Glide.animation(over: 0.32)
        static let drift = Glide.animation(over: 0.45)
        static let develop = Animation.linear(duration: Reveal.develop)
        static let takeoff: CGFloat = 16
        static let wait: Duration = .seconds(1)
    }

    /// 对话末尾的 Cue：来时从脚下弹起来，走时一缩、往上一跳没了（`LiveFigure`）
    nonisolated enum Hop {
        static let gone = 0.18
        static let arrives = Animation.spring(duration: 0.45, bounce: 0.34)
        static let leaves = Animation.easeIn(duration: gone)
    }

    /// 动静行首的星（`CueMatterRow`）：来了新的亮一下；他回了的橙星亮一下、变白，歇 `rests` 再收进那一行。
    nonisolated enum Star {
        static let rise = 0.18, settle = 0.5
        static let peak: CGFloat = 1.9
        static let rests: Duration = .milliseconds(900)
    }

    /// 没看过的消息沿边走一圈细绿、看过了淡掉（`FreshRim`）
    nonisolated enum Rim {
        static let draw = Animation.easeInOut(duration: 0.9).delay(0.15)
        static let fade = Animation.easeOut(duration: 0.7)
    }

    /// 钮上转圈的图形：指上去先朝要转的方向偏一点。重试点了在原处转完一圈，走到 `beat` 已过九成，提示这时才收；撤销的箭头不在原处转，直接滚回句首（`NoticeMark`）。
    nonisolated enum Spin {
        static let lean = 24.0
        static let beat: Duration = .milliseconds(280)
    }

    nonisolated enum Write {
        static let stroke = Animation.easeOut(duration: 0.45)
    }

    nonisolated enum Fade {
        static let duration: TimeInterval = 0.16
        static let yield: TimeInterval = 0.08
        static let settle: TimeInterval = 0.12
        static var timing: CAMediaTimingFunction { CAMediaTimingFunction(name: .easeOut) }
    }
}

#if os(iOS)
extension Motion.Fade {
    @MainActor static func animate(_ changes: @escaping () -> Void) {
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: changes)
    }
}
#endif
