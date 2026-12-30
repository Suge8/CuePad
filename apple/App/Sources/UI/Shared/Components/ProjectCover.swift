import CueStore
import SwiftUI

/// 项目自己的颜色铺成的一片细颗粒，每个项目一个形状（按它的 id），深浅色各一套颜色。上面淡、下面浓，名字直接写在上面。
/// 否决过：每个图标配一幅 Cue 的像素画（24 个图标分 12 幅，13 个项目撞了 4 对）、把图标立成一座、名画与照片（和项目没关系，抢名字）。
struct ProjectCoverImage: View {
    let project: Project
    /// 下沿散成细沙的那一截
    var fade: CGFloat = 0
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale

    init(_ project: Project, fade: CGFloat = 0) {
        self.project = project
        self.fade = fade
    }

    private struct Print: Hashable {
        let field: GrainGPU.Field
        let color: String
        let dark: Bool
    }

    private static let prints = GrainPrints<Print> { print in
        let tones = try await GrainGPU.shared.render(print.field)
        return ProjectField.image(tones, width: print.field.width, height: print.field.height, ramp: Palette(dark: print.dark).field(print.color))
    }

    var body: some View {
        GeometryReader { box in
            let print = Print(field: GrainGPU.Field(project.id, size: box.size, scale: scale, fade: fade), color: project.color, dark: palette.dark)
            ZStack { if let image = Self.prints[print] { Image(decorative: image, scale: 1).resizable().interpolation(.none) } }
                .frame(width: box.size.width, height: box.size.height)
                .debugSettling(Self.prints[print] == nil)
                .background { Color.clear.onAppear { Self.prints.want(print) }.id(print) }
        }
        .accessibilityHidden(true) // 合并项目卡内排除装饰，另包容器会把封面挡在合并之外。
        .allowsHitTesting(false)
    }
}
