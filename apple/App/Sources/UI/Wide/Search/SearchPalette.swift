import CueStore
import CueText
import SwiftUI

nonisolated private struct PaletteData: Sendable, Equatable {
    var matches: CardMatches
    var parents: [UUID: String]
    var subtasks: [UUID: TaskProgress]

    static func read(_ query: PaletteQuery, from store: isolated CueStore) throws -> PaletteData {
        let matches = try CardMatches.read(query, from: store)
        let cards = matches.entries.map(\.card), tasks = cards.filter(\.isTask)
        var parents: [UUID: String] = [:]
        for task in tasks {
            if let parent = task.parentID { parents[task.id] = try store.card(parent)?.title }
        }
        return PaletteData(matches: matches, parents: parents, subtasks: try store.subtaskProgress(of: tasks.map(\.id)))
    }
}

/// ⌘K 的搜索：Mac 与 iPad 宽屏同一块浮在主区上方的面板（手机是 `SearchScreen`）。Mac 单击选中、双击打开（同访达），触屏点一下就打开。
struct SearchPalette: View {
    enum Hit: Hashable {
        case session(String)
        case card(UUID)
        #if os(macOS)
        case action(ObjectIdentifier)
        #endif
    }

    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @PageActive private var active
    @State private var query = PaletteQuery()
    @State private var data: PaletteData?
    @State private var selection: Hit?
    @State private var sessions: SessionSearchData?
    #if os(macOS)
    @State private var actions: [MenuAction] = []
    #endif
    @FocusState private var focused: Bool

    private static let maxWidth: CGFloat = 840
    private static let listHeight: CGFloat = 400
    private static let listWidth: CGFloat = 380
    private static let sideBySide: CGFloat = 680

    var body: some View {
        panel
            .onChange(of: active, initial: true) {
                focused = active
                if active, query.text.isEmpty { query.text = DebugHooks.search }
            }
            // 关上时原样收回（`Growth`），收完才清回空白：当场清的话结果先没了，外形跟着变矮
            .task(id: active) {
                guard !active, (try? await Task.sleep(for: .seconds(Motion.Spring.nudge.settlingDuration))) != nil else { return }
                if query != PaletteQuery() {
                    query = PaletteQuery()
                    data = nil
                    sessions = nil
                }
                selection = hits.first
            }
            .background { shortcuts }
            .observing(services.store, id: query.cards, into: $data, onError: workspace.fail) { [query] store in
                try PaletteData.read(query, from: store)
            }
            .onChange(of: hits) {
                if selection.map(hits.contains) != true { selection = hits.first }
            }
            #if os(macOS)
            .onChange(of: query, initial: true) { findActions() }
            .onChange(of: active) { findActions() }
            #endif
            .modifier(sessionObservation)
    }

    private var sessionObservation: SessionObservation {
        SessionObservation(key: SessionKey(text: query.text, project: query.project, limit: query.endedLimit, moment: services.speech), data: $sessions)
    }

    private var panel: some View {
        VStack(spacing: 0) {
            header
            content
        }
        .frame(maxWidth: Self.maxWidth)
        .rowContainer(.rect(cornerRadius: Radius.card))
        .glass(in: .rect(cornerRadius: Radius.card), depth: .thick)
        .opacity(data == nil || sessions == nil ? 0 : 1)
    }

    private var header: some View {
        HStack(spacing: Spacing.item) {
            Image(.search).foregroundStyle(palette.ink2).readerHidden(true).allowsHitTesting(false)
            Field("搜索灵感、任务与会话", text: $query.text)
                .textFieldStyle(.plain).font(Typography.searchField)
                .focused($focused)
                .onSubmit { if let selection { open(selection) } }
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
            #if os(macOS)
            Keycap(text: "esc").allowsHitTesting(false)
            #endif
        }
        .padding(.horizontal, Spacing.block).frame(height: 52).fieldArea()
    }

    @ViewBuilder private var content: some View {
        FilterBar(query: $query, total: query.total(cards: data?.matches.total, sessions: sessions?.total))
             .padding(.horizontal, Spacing.inset).padding(.bottom, Spacing.item)
        Divider()
        ListWithPreview(listWidth: Self.listWidth, minimumWidth: Self.sideBySide, maxHeight: Self.listHeight) {
            results
            preview
        }
        .clipped()
        .environment(\.searchHighlight, query.text)
    }

    private func open(_ hit: Hit) {
        switch hit {
        case .session(let id): openSession(id)
        case .card(let id): if let entry = data?.matches.entries.first(where: { $0.id == id }) { open(entry.card) }
        #if os(macOS)
        case .action(let id): if let action = actions.first(where: { $0.id == id }) { perform(action) }
        #endif
        }
    }

    private func openSession(_ sessionID: String) {
        workspace.searching = false
        workspace.show(.session(sessionID))
    }

    private var selected: CardEntry? {
        guard case .card(let id) = selection else { return nil }
        return data?.matches.entries.first { $0.id == id }
    }

    private var selectedSession: SessionState? {
        guard case .session(let id) = selection else { return nil }
        return sessionRows.first { $0.sessionID == id }
    }

    private var sessionRows: [SessionState] {
        guard query.listsSessions, let sessions else { return [] }
        #if os(macOS)
        let shown = sessions.live.map(workspace.withHostedState)
        #else
        let shown = sessions.live
        #endif
        let live = SessionState.inListOrder(shown, state: \.self) { workspace.shown($0, talk: sessions.talks[$0.sessionID]) }
        let all = live + sessions.ended
        return query.kind == .sessions ? all : Array(all.prefix(PaletteQuery.sessionPeek))
    }

    private var hits: [Hit] {
        #if os(macOS)
        let actions = actions.map { Hit.action($0.id) }
        #else
        let actions: [Hit] = []
        #endif
        return actions + sessionRows.map { .session($0.sessionID) } + (data?.matches.entries.map { .card($0.id) } ?? [])
    }

    private var results: some View {
        ScrollViewReader { proxy in
            ResultsScroll(query: query) {
                LazyVStack(alignment: .leading, spacing: Spacing.hair) {
                    if query.isIdle {
                        SearchSuggestions(query: $query).padding(.top, Spacing.group)
                    } else if let data = data?.matches {
                        let rows = sessionRows
                        #if os(macOS)
                        let acts = !actions.isEmpty
                        if !actions.isEmpty {
                            title { Text("动作"); Text("\(actions.count)").foregroundStyle(palette.ink3) }
                            ForEach(actions) { row($0).id(Hit.action($0.id)) }
                        }
                        #else
                        let acts = false
                        #endif
                        if rows.isEmpty, data.groups.isEmpty, !acts {
                            Text(verbatim: String(localized: "没有找到灵感、任务或会话"))
                                .font(Typography.secondary).foregroundStyle(palette.ink2)
                                .padding(.vertical, Spacing.block)
                        }
                        if !rows.isEmpty, let sessions {
                            let total = sessions.total
                            title { Text("会话"); Text("\(total)").foregroundStyle(palette.ink3) }
                            ForEach(rows, id: \.sessionID) { row($0, in: sessions).id(Hit.session($0.sessionID)) }
                            if query.kind != .sessions, total > rows.count {
                                more(Text("全部 \(total) 个会话")) { query.kind = .sessions }
                            } else if query.kind == .sessions, sessions.endedTotal > sessions.ended.count {
                                more(Text("显示更多（还有 \(sessions.endedTotal - sessions.ended.count) 个）")) { query.sessionPages += 1 }
                            }
                        }
                        ForEach(data.groups) { group in
                            let project = workspace.catalog?.project(group.id)
                            title {
                                ProjectGlyph(project: project, size: 11)
                                Text(project?.shownName ?? "")
                                Text("\(group.cards.count)").foregroundStyle(palette.ink3)
                            }
                            ForEach(group.cards) { entry in row(entry).id(Hit.card(entry.id)) }
                        }
                        if data.total > data.shown {
                            more(Text(CountCopy.more(data.total - data.shown))) { query.pages += 1 }
                        }
                    }
                }
                .padding(.vertical, Spacing.item).padding(.horizontal, Spacing.block)
            }
            .onChange(of: selection) { if let selection { proxy.scrollTo(selection) } }
        }
    }

    private func title(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: Spacing.glyph, content: content)
            .font(Typography.label).foregroundStyle(palette.ink2)
            .padding(.top, Spacing.group).padding(.bottom, Spacing.hair)
    }

    private func more(_ title: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) { title }
            .buttonStyle(PressStyle(.inline)).font(Typography.meta).foregroundStyle(palette.ink2)
            .padding(.vertical, Spacing.item)
    }

    private func row(_ session: SessionState, in sessions: SessionSearchData) -> some View {
        let hit = Hit.session(session.sessionID), isSelected = selection == hit
        return SessionRow(
            session: session, project: workspace.catalog?.project(session.projectID), talk: sessions.talks[session.sessionID],
            task: sessions.tasks[session.sessionID], undelivered: sessions.undelivered[session.sessionID] ?? 0).equatable()
            .padding(.vertical, Spacing.item)
            .contentShape(.rect)
            .row(selected: isSelected)
            .picks { selection = hit } open: { openSession(session.sessionID) }
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { openSession(session.sessionID) }
    }

    private func row(_ entry: CardEntry) -> some View {
        let card = entry.card, text = entry.text
        let isSelected = selection == .card(card.id)
        return HStack(spacing: Spacing.item) {
            Group {
                if card.isTask {
                    TaskRingView(status: card.status, size: 14)
                } else {
                    Image(card.isFolder ? .folder : text.attachments.isEmpty ? .document : .attachment).foregroundStyle(palette.ink2)
                }
            }
            .frame(width: 16)
            .accessibilityElement()
            .accessibilityLabel(card.isFolder ? "文件夹" : Self.kindLabel(task: card.isTask, attachments: !text.attachments.isEmpty))
            Text(Highlight.matches(text.label, query.text)).font(Typography.body).lineLimit(1)
            Spacer()
            Group {
                if let folder = workspace.catalog?.folders.holding(card) { FolderMark(folder: folder) }
                Text(DateLabel.short(card.edited))
            }
            .font(Typography.meta).foregroundStyle(palette.ink2)
        }
        .frame(height: 34)
        .contentShape(.rect)
        .row(selected: isSelected)
        .picks { selection = .card(card.id) } open: { open(card) }
    }

    #if os(macOS)
    private func row(_ action: MenuAction) -> some View {
        let isSelected = selection == .action(action.id)
        return HStack(spacing: Spacing.item) {
            Image(.hotkey).foregroundStyle(palette.ink2).frame(width: 16).readerHidden(true)
            Text(Highlight.matches(action.title, query.text)).font(Typography.body).lineLimit(1)
            if !action.path.isEmpty { Text(action.path.joined(separator: " › ")).font(Typography.meta).foregroundStyle(palette.ink3).lineLimit(1) }
            Spacer()
            if let shortcut = action.shortcut { Keycap(text: shortcut) }
        }
        .frame(height: 34)
        .contentShape(.rect)
        .row(selected: isSelected)
        .picks { selection = .action(action.id) } open: { perform(action) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func findActions() {
        actions = active && query.kind == .all ? MenuAction.matching(query.text) : []
    }

    /// 先收起面板、等焦点回到页上再执行：菜单项多半发给此刻的第一响应者（拷贝、撤销、关闭这一块），面板开着时那是搜索框。
    private func perform(_ action: MenuAction) {
        workspace.searching = false
        Task {
            await NextFrame.wait()
            action.perform()
        }
    }
    #endif

    @ViewBuilder private var preview: some View {
        if let entry = selected, let data {
            let card = entry.card, text = entry.text
            let rest = CueSummary.snippet(card.body, matching: query.text.split(whereSeparator: \.isWhitespace).map(String.init), whole: true)
            let project = workspace.catalog?.project(card.projectID)
            VStack(alignment: .leading, spacing: Spacing.group) {
                Text(text.label).font(Typography.previewTitle).foregroundStyle(palette.ink)
                Text(Dotted(project?.shownName, workspace.catalog?.folders.holding(card)?.name, DateLabel.short(card.edited))).font(Typography.meta).foregroundStyle(palette.ink3)
                if card.isTask, let facts = Self.taskFacts(parent: data.parents[card.id], subtasks: data.subtasks[card.id]) {
                    Text(facts).font(Typography.meta).foregroundStyle(palette.ink2)
                }
                if let image = text.images.first { Thumbnail(hash: image, height: 150) }
                if !rest.isEmpty {
                    let body = Text(Highlight.matches(rest, query.text, base: VariableText.styled(rest, palette)))
                        .font(Typography.body).lineSpacing(Typography.lineSpacing).foregroundStyle(palette.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ViewThatFits(in: .vertical) {
                        body.fixedSize(horizontal: false, vertical: true)
                        ScrollView { body }
                    }
                }
                HStack(spacing: Spacing.group) {
                    Text("↩ 打开")
                    Text("⌘⇧C 复制")
                }
                .font(Typography.meta).foregroundStyle(palette.ink3).padding(.top, Spacing.tight)
            }
            .padding(Spacing.panel)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .paper()
            .padding(Spacing.item)
            .frame(maxHeight: .infinity, alignment: .top)
        } else if let session = selectedSession {
            VStack(alignment: .leading, spacing: Spacing.group) {
                let name = TaskName(sessions?.tasks[session.sessionID], session: session.title)
                    .or(place: session.place(in: workspace.catalog?.project(session.projectID)))
                Text(name: name.title, step: name.step, font: Typography.meta, ink: palette.ink3).font(Typography.previewTitle).foregroundStyle(palette.ink)
                Text(Dotted(workspace.catalog?.project(session.projectID)?.shownName, DateLabel.short(session.stateSince)))
                    .font(Typography.meta).foregroundStyle(palette.ink3)
                if let prompt = session.pendingPrompt ?? session.lastPrompt {
                    Text(Highlight.matches(prompt, query.text)).font(Typography.body).lineSpacing(Typography.lineSpacing)
                        .foregroundStyle(palette.ink).lineLimit(8)
                }
                if let reply = SessionProgress.line(of: session) {
                    Text(reply).font(Typography.secondary).foregroundStyle(palette.ink2).lineLimit(4)
                }
                Text("↩ 打开").font(Typography.meta).foregroundStyle(palette.ink3).padding(.top, Spacing.tight)
            }
            .padding(Spacing.panel)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .paper()
            .padding(Spacing.item)
            .frame(maxHeight: .infinity, alignment: .top)
        } else {
            Spacer().frame(maxWidth: .infinity)
        }
    }

    private static func kindLabel(task: Bool, attachments: Bool) -> LocalizedStringResource {
        switch (task, attachments) {
        case (true, false): "任务"
        case (true, true): "任务，含附件"
        case (false, false): "灵感"
        case (false, true): "灵感，含附件"
        }
    }

    private static func taskFacts(parent: String?, subtasks: TaskProgress?) -> Dotted? {
        Dotted(parent.map { String(localized: "上级：\($0)") }, subtasks.map(TaskCopy.progress)).nonEmpty
    }

    private var shortcuts: some View {
        ZStack {
            Button("复制") { if let entry = selected { workspace.copy(entry.card.handout) } }
                .keyboardShortcut("c", modifiers: [.command, .shift])
        }
        .opacity(0).frame(width: 0, height: 0).readerHidden(true)
    }

    private func move(_ step: Int) {
        let all = hits
        guard !all.isEmpty else { return }
        let index = selection.flatMap(all.firstIndex) ?? -step
        selection = all[min(max(index + step, 0), all.count - 1)]
    }

    /// 灵感与文件夹先翻到它在的那一页：编辑器盖在那上面。任务进它的对话，别的块不动。
    private func open(_ card: Card) {
        workspace.searching = false
        if card.isTask { return workspace.open(card) }
        if let folder = workspace.catalog?.folders.holding(card) {
            workspace.show(.folder(folder.id))
        } else if card.projectID != workspace.currentProject || workspace.currentFolder != nil {
            workspace.show(.project(card.projectID))
        }
        workspace.open(card)
    }
}
