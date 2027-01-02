import CueStore
import SwiftUI

/// 一个会话的作品：正在运行的网页在最前，往下一天一段、最近的在前。
/// 一组是对话里挨着写的几份，上面是说到它们的那句，点它回到对话里那一处。
struct WorksPage: View {
    let session: UUID
    /// 手机上网页从那一行长开（`livePhoneCover`）
    var zoom: Namespace.ID?
    @State private var log: WorkLog?
    @State private var opened: PreviewOpening?
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    var body: some View {
        let live = workspace.livePages(session).first
        ScrollViewReader { reader in ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let live { running(live) }
                ForEach(log?.days ?? []) { day in
                    head(day)
                    ForEach(day.groups) { group in
                        VStack(alignment: .leading, spacing: Spacing.item) {
                            said(group)
                            WorkGroup(works: group.works, zoom: Self.zoom, tallest: WorkGroup.wall, open: open) { workspace.quote($0, in: group.entry, of: session) }
                        }
                        .padding(.bottom, Spacing.part)
                    }
                }
            }
            .padding(.horizontal, Spacing.page).padding(.vertical, Spacing.item)
        }
        .onChange(of: log == nil) {
            if let last = workspace.chatSought, last.session == session, let group = log?.groups.first(where: { $0.items.contains { $0.id == last.work } }) { reader.scrollTo(group.id, anchor: .center) }
        } }
        .overlay { if log?.days.isEmpty == true, live == nil { EmptyState(mascot: .search, title: "还没有作品").padding(.horizontal, Spacing.page) } }
        .background(palette.desk)
        .previewPresenter($opened, reply: log?.session.map { .session($0) })
        .observing(services.store, id: session, into: $log, onError: workspace.fail) { [session] store in try WorkLog.read(session, from: store) }
    }

    /// 点开一份，左右翻的是这个会话的全部，次序同页上的
    private func open(_ work: PreviewItem) {
        let groups = log?.groups ?? []
        let entries = Dictionary(groups.flatMap { group in group.items.map { ($0.id, group.entry) } }) { first, _ in first }
        opened = PreviewOpening(preview: work, batch: groups.flatMap(\.items), group: Self.zoom, entries: entries)
    }

    private func head(_ day: WorkLog.Day) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
            Text(verbatim: ChatTime.day(day.id) ?? String(localized: "今天")).font(Typography.sectionTitle).foregroundStyle(palette.ink)
            Text(day.count, format: .number).font(Typography.secondary).foregroundStyle(palette.ink3)
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        .padding(.top, Spacing.item).padding(.bottom, Spacing.group)
    }

    private func said(_ group: WorkLog.Group) -> some View {
        let time = ChatTime.time(group.at)
        return Button { workspace.showInChat(group, of: session) } label: {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                Text(unwidowed: group.said?.nonEmpty ?? time).font(Typography.secondary).foregroundStyle(palette.ink2).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if group.said?.nonEmpty != nil { Text(verbatim: time).font(Typography.caption).foregroundStyle(palette.ink3).fixedSize() }
                Chevron(.forward).foregroundStyle(palette.ink3)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.row)
        .accessibilityHint("回到对话里那一处")
        .help("回到对话里那一处")
    }

    private func running(_ page: URL) -> some View {
        let row = Button { workspace.toggleLivePreview(of: SessionRoute(id: session, sessionID: log?.session?.sessionID)) } label: {
            HStack(spacing: Spacing.group) {
                Image(.livePreview).font(Glyph.large).foregroundStyle(palette.signature)
                    .frame(width: Self.mark, height: Self.mark).background(palette.fill, in: .rect(cornerRadius: Radius.block))
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    Text(verbatim: LiveAddress.shown(page)).font(Typography.secondaryBold).foregroundStyle(palette.ink).lineLimit(1).truncationMode(.middle)
                    Text("正在运行").font(Typography.caption).foregroundStyle(palette.ink3)
                }
                Spacer(minLength: 0)
                Chevron(.forward).foregroundStyle(palette.ink3)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.row)
        .disabled(log == nil)
        .padding(.bottom, Spacing.block)
        return Group { if let zoom { row.matchedTransitionSource(id: session, in: zoom) } else { row } }
    }

    private static let zoom = "works", mark: CGFloat = 44
}

/// 宽屏上挂在会话右边的那一块
struct WorksPane: View {
    let session: UUID
    @Environment(Workspace.self) private var workspace

    var body: some View {
        WorksPage(session: session)
            .underHead(Chrome.band)
            .overlay(alignment: .top) { PaneHead { PaneTitle(title: String(localized: "作品"), close: { workspace.toggleWorks(of: session) }) } }
    }
}

#if os(iOS)
extension View {
    /// 手机上铺满屏的作品页：从会话页右上角那颗钮长开、收回
    func worksCover(_ session: UUID, zoom: Namespace.ID) -> some View { modifier(WorksCover(session: session, zoom: zoom)) }
}

private struct WorksCover: ViewModifier {
    let session: UUID
    let zoom: Namespace.ID
    @Namespace private var inside
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: Binding { workspace.showsWorks(session) } set: { if !$0 { workspace.worksCover = nil } }) {
            NavigationStack {
                WorksPage(session: session, zoom: inside)
                    .underGlass()
                    .floatingHeader("作品")
                    .toolbar { BarGlass(placement: .cancellationAction) { Button("关闭", icon: .close, role: .cancel) { workspace.worksCover = nil } } }
            }
            .overlay { StatusBarBlur() }
            .livePhoneCover(session, overWorks: true, zoom: inside)
            .navigationTransition(.zoom(sourceID: session, in: zoom))
        }
    }
}
#endif

/// 会话右上角那颗钮：它最近两份有画面的叠成一摞，正在运行的网页压在最上面。点开是它的作品；还没有作品的，直接开正在运行的。
struct SideTool: View {
    let session: SessionRoute
    let previews: [PreviewItem]
    let follow: Binding<ChatFollow>
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let kept = previews.reversed().lazy.filter { !$0.isMissing }, pictures = Array(kept.filter { DeliverableTile.pictured($0.kind) }.prefix(2))
        let works = pictures.isEmpty ? Array(kept.prefix(2)) : pictures, live = workspace.liveButton(session.id)
        if !works.isEmpty || live != nil {
            let shows = live?.isShowing == true, on = shows || workspace.showsWorks(session.id)
            let label = (works.isEmpty || shows ? live?.label : nil) ?? "作品"
            Button { workspace.toggleSide(of: session, hasWorks: !works.isEmpty, atNewest: follow.wrappedValue.atNewest) } label: {
                Label { Text(label) } icon: {
                    if works.isEmpty { Image(.livePreview) } else { WorkPile(works: works, live: live != nil) }
                }
            }
            .toggledOn(on)
            .help(Text(label))
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}

/// 像刚洗出来的两张相片。新到的一份落在最上面。
private struct WorkPile: View {
    let works: [PreviewItem]
    let live: Bool
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    private enum Sheet: Hashable {
        case live, work(UUID), blank
    }

    var body: some View {
        let side: CGFloat = workspace.layout == .wide ? 17 : 25
        let sheets = Array(((live ? [.live] : []) + works.map { Sheet.work($0.id) } + [.blank]).prefix(2))
        ZStack {
            ForEach(sheets.reversed(), id: \.self) { sheet in
                let top = sheet == sheets[0]
                face(sheet, side: side)
                    .frame(width: side, height: side)
                    .clipShape(.rect(cornerRadius: Radius.chip))
                    .overlay(RoundedRectangle(cornerRadius: Radius.chip).strokeBorder(palette.folderSheet, lineWidth: side / 16))
                    .elevation(.hover)
                    .rotationEffect(.degrees(top ? -6 : 12))
                    .offset(x: side * (top ? -0.14 : 0.14), y: side * (top ? 0.085 : -0.085))
                    .zIndex(top ? 1 : 0)
                    .transition(Motion.pop)
            }
        }
        .animation(Motion.nudge, value: sheets)
    }

    @ViewBuilder private func face(_ sheet: Sheet, side: CGFloat) -> some View {
        switch sheet {
        case .live: palette.paperLit.overlay { Image(.livePreview).font(Glyph.at(side * 0.56)).foregroundStyle(palette.signature) }
        case .work(let id): if let work = works.first(where: { $0.id == id }) { WorkStamp(work: work, side: side) }
        case .blank: palette.track
        }
    }
}

private struct WorkStamp: View {
    let work: PreviewItem
    let side: CGFloat
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @State private var look: DeliverableLook?

    var body: some View {
        let pixels = Int(side * scale), image = look?.image ?? services.thumbs[work.key]?.detail
        palette.paperLit
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFill()
                } else {
                    Image(DeliverableTile.icon(work.kind)).font(Glyph.at(side * 0.56)).foregroundStyle(palette.ink2)
                }
            }
            .look(of: work, in: LookBox(width: pixels, height: pixels, fills: true, framed: true), into: $look)
    }
}
