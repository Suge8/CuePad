import SwiftUI

extension View {
    /// 按条件不进读屏：看不见的那层、那段，占位的空行，换态时藏起的备选。iOS 上 `accessibilityHidden` 只在显式的无障碍容器里生效——
    /// 直接挂在 ZStack、HStack 里，或自己收成一个元素再挂，旁白照样逐个念到，透明度为 0 的也一样（模拟器旁白实测）；
    /// 所以 iOS 上给它包一层只装它自己的容器，不依赖上面有没有。Mac 的无障碍树照直接写法就藏得住（bcu 实测），那里不包、照旧直接写。
    /// 里面也先收成容器再说藏不藏：直接写在内容上的话，内容空着时系统（26、27）会当场造一个和它一样大的空元素来挂这条属性，
    /// 不藏时旁白就停在它上面、盖住底下的整页。
    /// 已合并成一个元素（`children: .combine`）里的那一句照直接写：合并元素里藏得住，这层容器反而把它挡在合并之外。
    @ViewBuilder func readerHidden(_ hidden: Bool) -> some View {
        #if os(iOS)
        ZStack { accessibilityElement(children: .contain).accessibilityHidden(hidden) }.accessibilityElement(children: .contain)
        #else
        accessibilityHidden(hidden)
        #endif
    }
}
