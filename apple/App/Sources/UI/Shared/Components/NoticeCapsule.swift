import CueStore
import SwiftUI

struct NoticeSlot: View {
    let place: NoticeCapsule.Place
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let notice = workspace.noticeInRail == (place == .rail) ? workspace.notice : nil
        ZStack {
            if let notice {
                NoticeCapsule(notice: notice, place: place)
                    .transition(Motion.surface(from: place == .rail ? .bottom : .top))
            }
        }
        .animation(notice == nil ? Motion.fade : Motion.nudge ?? Motion.fade, value: notice)
        .onChange(of: workspace.noticeInRail) { workspace.holdNotice(false) }
    }
}

struct NoticeCapsule: View {
    enum Place: Equatable {
        case head(fills: Bool)
        case rail
    }

    let notice: Workspace.Notice
    let place: Place
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var hovering = false
    @State private var landed = false
    @State private var armed = false
    @FocusState private var focus: NoticeRow.Part?

    private var held: Bool { hovering || focus != nil || voiceOver || DebugHooks.noticeHeld }
    private var acts: Bool { notice.link != nil || notice.action != nil }

    var body: some View {
        let height = ControlSize.regular.height
        Group {
            switch place {
            case .head(let fills):
                Group {
                    if notice.worded {
                        row(font: Typography.secondary, lines: 2, inset: ControlSize.regular.verticalPadding).frame(minHeight: height)
                    } else {
                        ViewThatFits(in: .vertical) {
                            row(font: Typography.secondary, lines: 2, inset: ControlSize.regular.verticalPadding)
                            row(font: Typography.meta, lines: 2, inset: Spacing.tight)
                            row(font: Typography.secondary, lines: 1, inset: ControlSize.regular.verticalPadding)
                        }
                        .frame(height: height)
                    }
                }
                #if os(iOS)
                .dynamicTypeSize(...FloatingHeaderLayout.largestType)
                #endif
                .frame(maxWidth: fills ? .infinity : nil)
            case .rail:
                row(font: Typography.secondary, lines: 4, inset: ControlSize.regular.verticalPadding).frame(minHeight: height)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .glass(in: .rect(cornerRadius: height / 2), interactive: acts)
        .elevation(.panel)
        .onHover { hovering = $0 }
        #if os(macOS)
        .presetHover($hovering)
        #endif
        .gesture(DragGesture(minimumDistance: Self.fling).onEnded { _ in workspace.notice = nil })
        .allowsHitTesting(notice.takesHits && armed)
        .task(id: notice.id) {
            armed = false
            guard (try? await Task.sleep(for: Self.arming)) != nil else { return }
            armed = true
        }
        .onChange(of: held, initial: true) { was, now in if was != now || now { workspace.holdNotice(now) } }
        .onChange(of: notice.id, initial: true) {
            if held { workspace.holdNotice(true) }
            AccessibilityNotification.Announcement(notice.text.spoken).post()
            if workspace.soundedNotice != notice.id {
                workspace.soundedNotice = notice.id
                if let sound = notice.sound { workspace.services.settings.play(sound) }
            }
            landed = false
            withAnimation((Motion.nudge ?? Motion.fade).delay(Motion.Fade.settle)) { landed = true }
        }
        .accessibilityHint(notice.link == nil ? "" : "去那里看看")
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityAction(.escape) { workspace.notice = nil }
    }

    private func row(font: Font, lines: Int, inset: CGFloat) -> NoticeRow {
        NoticeRow(notice: notice, font: font, lines: lines, inset: inset, landed: landed, focus: $focus)
    }

    private static let fling: CGFloat = 16
    private static let arming: Duration = .milliseconds(500)
}

private extension Workspace.Notice {
    /// 带字的钮（"接入"）：放得下就同字排一行、钮在行尾；放不下字不让钮挤窄，钮换到字底下的行尾，字占满整宽。
    /// 只有图标的撤销钮窄，一直排在行尾。
    var worded: Bool { action.map { $0.undoes == nil } ?? false }
}

/// 提示条里的那一行。胶囊按放不放得下在几种摆法里挑一种，所以它自己是一个类型：写成 `some View` 的函数时整行的类型在胶囊里展开五遍，
/// 启动后第一条提示冒出来那一下，主线程光拼类型就要十几毫秒。
private struct NoticeRow: View {
    enum Part { case link, action }

    let notice: Workspace.Notice
    let font: Font
    let lines: Int
    let inset: CGFloat
    let landed: Bool
    let focus: FocusState<Part?>.Binding
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        Group {
            if notice.worded {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) {
                        message().lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        actionButton
                    }
                    VStack(alignment: .trailing, spacing: 0) {
                        message(trailing: ControlSize.regular.padding).lineLimit(lines).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        actionButton.padding(.bottom, Spacing.tight).padding(.top, -inset)
                    }
                }
            } else {
                HStack(spacing: 0) {
                    message()
                    actionButton
                }
                .lineLimit(lines)
                .fixedSize(horizontal: false, vertical: lines > 1)
            }
        }
        .font(font).emphasis(.bold)
    }

    @ViewBuilder private var actionButton: some View {
        if let action = notice.action {
            Group {
                if action.undoes != nil {
                    Button(action.title, icon: .undo) { workspace.run(action) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(ControlButtonStyle(kind: .icon, size: .compact))
                        .help(action.title)
                } else {
                    Button(action.title) { workspace.run(action) }
                        .buttonStyle(ControlButtonStyle(kind: .quiet, size: .compact))
                }
            }
            .focused(focus, equals: .action)
            .fixedSize()
            .padding(.trailing, Spacing.tight)
        }
    }

    /// 没有去处时不是按钮：停用的按钮整块压淡，字只剩一半深，键盘也不该停在点了没反应的东西上。
    @ViewBuilder private func message(trailing: CGFloat? = nil) -> some View {
        let label = HStack(spacing: Spacing.glyph) {
            Label { Text(unwidowed: notice.text).contentTransition(.opacity) } icon: {
                Group {
                    if let status = notice.status { StateDot(shown: SessionShown(status: status)) } else { Image(notice.tone.icon).readerHidden(true) }
                }
                .scaleEffect(landed || Motion.reduced ? 1 : 0.6).opacity(landed ? 1 : 0)
            }
            if notice.link != nil { Chevron(.forward).foregroundStyle(palette.ink3) }
        }
        .multilineTextAlignment(.leading)
        .foregroundStyle(notice.isError ? palette.failure : palette.ink)
        .padding(.leading, ControlSize.regular.padding)
        .padding(.trailing, trailing ?? (notice.action == nil ? ControlSize.regular.padding : Spacing.tight))
        .padding(.vertical, inset)
        if let link = notice.link {
            Button { workspace.go(to: link) } label: { label.pressFace(.rect(cornerRadius: ControlSize.regular.height / 2)) }
                .buttonStyle(PressStyle())
                .focused(focus, equals: .link)
        } else {
            label.contentShape(.rect).onTapGesture { workspace.notice = nil }
        }
    }
}
