import CueStore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// 做完那一列右上角分享出去的一张图：两周做完几件、用掉多少 token。日期是水面，山是每天做完几件，水下的冰是每天用掉多少，最高的那天各写着多少。
/// 不写任务名与项目名。看到的与发出去的是同一张。
struct DoneShare: View {
    let days: DoneDays
    @State private var made: Result<Made, any Error>?
    @Environment(\.palette) private var palette

    private struct Made {
        let image: CGImage
        let file: URL
    }

    private var poster: DonePoster { DonePoster(days: days) }

    var body: some View {
        VStack(spacing: Spacing.section) {
            ZStack {
                switch made {
                case .success(let made): Image(decorative: made.image, scale: 1).resizable().transition(.opacity)
                case .failure: palette.fill.overlay { Text("图片生成失败").foregroundStyle(palette.ink2) }
                case nil: palette.fill
                }
            }
            .aspectRatio(DonePoster.size.width / DonePoster.size.height, contentMode: .fit)
            .clipShape(.rect(cornerRadius: Radius.sheet))
            .accessibilityElement().accessibilityLabel(Text(verbatim: poster.spoken)).accessibilityAddTraits(.isImage)
            if case .success(let made) = made {
                ShareLink(item: made.file, preview: SharePreview(poster.range, image: Image(decorative: made.image, scale: 1))) { Label("分享", icon: .share) }
                    .buttonStyle(ControlButtonStyle(kind: .primary))
            } else {
                Button("分享", icon: .share) {}.buttonStyle(ControlButtonStyle(kind: .primary)).disabled(true)
            }
        }
        .padding(Spacing.section)
        .debugSettling(made == nil)
        .task {
            do {
                let image = try await poster.image()
                let file = FileManager.default.temporaryDirectory.appending(path: "CuePad \(poster.range).png")
                try await Self.write(image, to: file)
                withAnimation(Motion.fade) { made = .success(Made(image: image, file: file)) }
            } catch { made = .failure(error) }
        }
        #if os(iOS)
        .frame(maxWidth: 380)
        .presentationDetents([.height(520)]).presentationDragIndicator(.visible)
        #else
        .frame(width: 360)
        #endif
    }

    @concurrent private static func write(_ image: CGImage, to file: URL) async throws {
        guard let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}

struct DonePoster {
    let days: DoneDays

    static let size = CGSize(width: 400, height: 500)
    private static let scale: CGFloat = 3
    /// 水面在哪、日期那一条多高、山与冰各占多高
    private static let water: CGFloat = 236, band: CGFloat = 22, land: CGFloat = 126, ice: CGFloat = 72
    private static let deep = size.height - water - band
    /// 图自己的几何：大小固定，不跟界面的间距档
    private static let margin: CGFloat = 28, head: CGFloat = 24, foot: CGFloat = 22, cue: CGFloat = 46, logo: CGFloat = 26
    /// 小字与底下大数的基线隔多远。按基线摆：中文的圆体与英文的系统字体，同一字号行高差一大截
    private nonisolated static let leading: CGFloat = 58

    private var counts: [Int] { days.days.map(\.count) }
    private var tokens: [Int] { days.days.map(\.tokens) }

    var range: String {
        guard let first = days.days.first?.date, let last = days.days.last?.date else { return "" }
        return (first..<last).formatted(.interval.month(.abbreviated).day())
    }

    private var done: String { Self.tasks(counts.reduce(0, +)) }
    private var spent: String { String(localized: "\(DoneDays.short(tokens.reduce(0, +))) token") }
    private static func tasks(_ count: Int) -> String { String(localized: "\(count) 个任务") }

    var spoken: String {
        ([String(localized: "两周做完"), done] + (days.hasTokens ? [String(localized: "消耗"), spent] : [])).joined(separator: " ")
    }

    func image() async throws -> CGImage {
        let wide = Self.size.width
        func paint(_ values: [Int], height: CGFloat, ramp: [Color], ridged: Bool = false) async throws -> CGImage {
            let size = CGSize(width: wide, height: height)
            return try await GrainGPU.shared.render(GrainGPU.Hills(
                size: size, crest: GrainHills.crest(values, full: max(1, values.max() ?? 0), size: size, edge: 0), deep: height * 0.63, ramp: ramp, scale: Self.scale, ridged: ridged))
        }
        let sky = try await GrainSky(period: .day, size: CGSize(width: wide, height: Self.water), horizon: 0.86).image(scale: Self.scale)
        let land = try await paint(counts, height: Self.land, ramp: Palette.Poster.land, ridged: true)
        let sea = try await paint(counts.map { _ in 1 }, height: Self.deep, ramp: Palette.Poster.sea)
        let ice = days.hasTokens ? try await paint(tokens, height: Self.ice, ramp: Palette.Poster.ice) : nil
        let renderer = ImageRenderer(content: sheet(sky: sky, land: land, sea: sea, ice: ice))
        renderer.scale = Self.scale
        guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
        return image
    }

    private func sheet(sky: CGImage, land: CGImage, sea: CGImage, ice: CGImage?) -> some View {
        let summit = Self.summit(counts, height: Self.land), pit = Self.summit(tokens, height: Self.ice)
        // 站在图里，不出边
        let top = CGPoint(x: min(max(summit.x, Self.margin), Self.size.width - Self.margin), y: summit.y)
        // 山顶在左半边时大字让到右边
        let left = top.x > Self.size.width / 2
        return ZStack(alignment: .topLeading) {
            Palette.Poster.sea[0]
            grain(sky, height: Self.water)
            CueLineFace(.done).frame(width: Self.cue, height: Self.cue)
                .position(x: top.x, y: Self.water - top.y - 15)
            grain(land, height: Self.land).offset(y: Self.water - Self.land)
            grain(sea, height: Self.deep).scaleEffect(y: -1).offset(y: Self.water + Self.band)
            Palette.Poster.water.frame(height: Self.band + 1).offset(y: Self.water)
            if let ice {
                grain(ice, height: Self.ice).scaleEffect(y: -1).offset(y: Self.water + Self.band)
                Text(verbatim: DoneDays.short(tokens.max() ?? 0)).font(Typography.posterNoteBold).fixedSize()
                    .position(x: min(max(pit.x, Self.margin * 1.5), Self.size.width - Self.margin * 1.5), y: Self.water + Self.band + pit.y + 10)
            }
            HStack(spacing: 0) {
                ForEach(days.days, id: \.date) { day in
                    Text(Calendar.current.component(.day, from: day.date), format: .number).opacity(0.85).frame(maxWidth: .infinity)
                }
            }
            .font(Typography.posterDay).frame(height: Self.band).offset(y: Self.water)
            peak(top, left: left)
            figure("两周做完", done, alignment: left ? .leading : .trailing)
            .frame(maxWidth: .infinity, alignment: left ? .leading : .trailing).padding(.horizontal, Self.margin).padding(.top, Self.head)
            VStack(alignment: .leading, spacing: Spacing.item) {
                if days.hasTokens { figure("消耗", spent) }
                HStack(spacing: Spacing.glyph) {
                    Text(verbatim: range).font(Typography.posterNote).opacity(0.72)
                    Spacer()
                    Image(.cue).resizable().scaledToFit().frame(width: Self.logo, height: Self.logo)
                    Text(verbatim: "CuePad").font(Typography.posterName)
                }
            }
            .padding(.horizontal, Self.margin).padding(.bottom, Self.foot).frame(maxHeight: .infinity, alignment: .bottom)
        }
        .foregroundStyle(Palette(dark: true).onMedia)
        .frame(width: Self.size.width, height: Self.size.height).clipped()
        .environment(\.colorScheme, .light)
    }

    /// 最高那天几件，写在 Cue 朝着边的那一侧，不挨着大字；边上放不下时写到另一侧
    private func peak(_ top: CGPoint, left: Bool) -> some View {
        let room = left ? Self.size.width - top.x : top.x, outward = room > 112, right = left == outward
        return Text(verbatim: Self.tasks(counts.max() ?? 0)).font(Typography.posterNoteBold).fixedSize()
            .frame(width: 0, alignment: right ? .leading : .trailing)
            .position(x: top.x + (right ? 1 : -1) * (Self.cue / 2 + Spacing.glyph), y: Self.water - top.y - 14)
    }

    /// 数放大，数后面的单位小一档
    private func figure(_ lead: LocalizedStringKey, _ text: String, alignment: HorizontalAlignment = .leading) -> some View {
        let number = text.prefix { $0.isNumber || $0.isPunctuation }
        return ZStack(alignment: Alignment(horizontal: alignment, vertical: .firstTextBaseline)) {
            Text(lead).font(Typography.posterLead).alignmentGuide(.firstTextBaseline) { $0[.firstTextBaseline] + Self.leading }
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                Text(verbatim: String(number)).font(Typography.posterFigure)
                Text(verbatim: text.dropFirst(number.count).trimmingCharacters(in: .whitespaces)).font(Typography.posterUnit)
            }
        }
        .lineLimit(1)
    }

    private func grain(_ image: CGImage, height: CGFloat) -> some View {
        Image(decorative: image, scale: 1).resizable().interpolation(.none).frame(width: Self.size.width, height: height)
    }

    /// 最高的那天：横着在哪、多高
    private static func summit(_ values: [Int], height: CGFloat) -> CGPoint {
        let points = GrainHills.crest(values, full: max(1, values.max() ?? 0), size: CGSize(width: size.width, height: height), edge: 0).dropFirst().dropLast()
        return points.max { $0.y <= $1.y } ?? .zero
    }
}
