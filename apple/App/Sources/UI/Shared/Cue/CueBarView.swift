#if os(macOS)
import SwiftUI

struct CueBarView: View {
    let bar: CueBar?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.item) {
            CueStatusRow()
                .padding(.horizontal, Spacing.group).padding(.vertical, Spacing.item)
                .glass(in: .rect(cornerRadius: Radius.sheet))
            CueComposer(style: .bar(opens: bar?.opens ?? 0), dismiss: { bar?.hide() }, sent: { bar?.hide() })
        }
        .frame(width: Self.width)
        .environment(\.glassDepth, .thick)
    }

    private static let width: CGFloat = 560
}

struct CueBarTargets: View {
    let targets: [CueBarTarget]
    let aim: CueBarTarget
    let project: UUID
    let pick: (CueBarTarget) -> Void
    let choose: (UUID) -> Void
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Namespace private var slot

    var body: some View {
        HStack(spacing: Spacing.item) {
            HStack(spacing: 0) {
                ForEach(targets, id: \.self, content: segment)
            }
            .padding(Spacing.hair)
            .background(palette.fill, in: .capsule)
            .animation(Motion.nudge, value: aim)
            Keycap(text: "⇥").help("按 Tab 切换去向")
            Spacer(minLength: 0)
            if aim != .cue { DestinationMenu(project: project, choose: choose).transition(.opacity) }
        }
        .animation(Motion.fade, value: aim == .cue)
    }

    private func segment(_ target: CueBarTarget) -> some View {
        let on = target == aim
        return Button { pick(target) } label: {
            HStack(spacing: Spacing.tight) {
                Image(icon(target)).font(Glyph.small).foregroundStyle(on ? palette.signature : palette.ink3)
                Text(title(target)).lineLimit(1)
            }
            .font(Typography.metaBold)
            .foregroundStyle(on ? palette.ink : palette.ink2)
            .padding(.horizontal, Spacing.group)
            .frame(height: ControlSize.inline.height)
            .background {
                if on {
                    Capsule().fill(palette.dark ? palette.selection : palette.paperLit).overlay(Capsule().strokeBorder(palette.hair))
                        .matchedGeometryEffect(id: "on", in: slot)
                }
            }
            .pressFace(.capsule)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func icon(_ target: CueBarTarget) -> Icon {
        switch target {
        case .cue: .cue
        case .idea: .idea
        case .task: .task
        }
    }

    private func title(_ target: CueBarTarget) -> String {
        switch target {
        case .cue: workspace.cue.name
        case .idea: String(localized: "灵感")
        case .task: String(localized: "任务")
        }
    }
}

#endif

import CueStore
import SwiftUI

struct CueStatusRow<Trailing: View>: View {
    var font = Typography.bodyBold
    var status = true
    @ViewBuilder var trailing: Trailing
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(unread: workspace.cue.unread)
            row(unread: 0)
        }
        .animation(Motion.fade, value: workspace.cue.unread)
        .animation(Motion.fade, value: workspace.cue.presence)
        .animation(Motion.fade, value: status)
    }

    private func row(unread: Int) -> some View {
        let cue = workspace.cue
        return HStack(spacing: Spacing.item) {
            CueEntryAvatar()
            VStack(alignment: .leading, spacing: Spacing.hair) {
                Text(cue.name).font(font).emphasis(cue.unread > 0 ? .bold : nil).foregroundStyle(palette.ink).lineLimit(1)
                if status { CueStatusLine(status: CueStatus(workspace)).lineLimit(1).transition(.opacity) }
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            if unread > 0 { UnreadCount(count: unread).font(Typography.meta) }
            trailing
        }
    }
}

struct CueEntryAvatar: View {
    var size = CueAvatar.Size.row
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        CueAvatar(workspace.cue.beat, size: size).relaySpot(cue: .entry)
            .background { CueArrival(color: palette.replied, reach: 1.5) }
    }
}

struct UnreadCount: View {
    let count: Int
    @Environment(\.palette) private var palette

    var body: some View {
        if count > 0 {
            HStack(spacing: Spacing.glyph) {
                StatusDot(color: palette.replied)
                Text(count, format: .number).emphasis(.bold).rolling(.numericText(value: Double(count)))
            }
            .foregroundStyle(palette.replied)
            .fixedSize()
            .transition(.opacity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(count) 条新消息")
        }
    }
}

/// Cue 名字底下那一行此刻写什么；nil 是没有这一行。写不写、占不占地方（`CuePlate`）都由它定。
enum CueStatus: Equatable {
    case syncing
    /// Cue 那台 Mac 的近况收不到：底下的数是断开之前的，不写
    case unheard(String)
    case counts([CueNow.Entry])

    init?(_ workspace: Workspace) {
        let cue = workspace.cue, services = workspace.services, counts = cue.now.counts
        if services.syncing.showsCatchingUp(on: cue.hostID) {
            self = .syncing
        } else if cue.hostID.map(services.speech.hears) == false { // Cue 没在哪台启用过就没有收不收得到
            self = .unheard(SyncSummary(services.syncing.state.status).title)
        } else if !counts.isEmpty {
            self = .counts(counts)
        } else {
            return nil
        }
    }
}

struct CueStatusLine: View {
    let status: CueStatus?
    var font = Typography.meta
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack(alignment: .leading) {
            switch status {
            case .syncing: SyncingLabel().transition(.handOff)
            case .unheard(let title): Text(verbatim: title).foregroundStyle(palette.ink3).transition(.handOff)
            case .counts(let counts):
                Text(line(counts)).foregroundStyle(palette.ink2).rollingCount(counts)
                    .accessibilityLabel(Dotted(counts.map(\.words)).spoken).transition(.handOff)
            case nil: EmptyView()
            }
        }
        .font(font)
        .animation(Motion.fade, value: status)
    }

    private func line(_ counts: [CueNow.Entry]) -> AttributedString {
        counts.enumerated().reduce(into: AttributedString()) { line, next in
            if next.offset > 0 { line += AttributedString(Dotted.separator) }
            line += next.element.line(number: next.element.tone.color(palette))
        }
    }
}

extension CueStatusRow where Trailing == EmptyView {
    init(font: Font = Typography.bodyBold, status: Bool = true) { self.init(font: font, status: status) { EmptyView() } }
}
