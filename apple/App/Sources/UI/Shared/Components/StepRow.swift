import CueStore
import CueText
import SwiftUI

struct StepRow: View {
    let item: ChatMessage.Tools.Item
    let session: SessionState
    let message: UUID?
    let index: Int
    @Environment(\.palette) private var palette
    @Environment(AppServices.self) private var services
    @State private var opened: Opened?
    @State private var fetching: UUID?
    /// 这一步同时只有一个取详情的请求在路上：在路上时调用又变了只记下，回来后再按最新的调用取一次（`refresh`）
    @State private var asking: UUID?
    @State private var behind = false

    /// refreshing：Agent 往展开着的这一步又并进了调用，照旧显示并进前的详情，等按新调用取回的换上
    enum Opened: Equatable { case loading, ready(ToolCallDetail), refreshing(ToolCallDetail), missing(String) }

    var body: some View {
        if let calls = item.calls, running == nil {
            Fold(open: Binding { opened != nil } set: { $0 ? open() : close() }) {
                row(open: opened != nil)
            } content: {
                switch opened {
                case .ready(let detail), .refreshing(let detail): if beyondTitle(detail).isEmpty { note(Text("这一步没有更多内容")) } else { StepDetail(detail: beyondTitle(detail)) }
                case .missing(let why): note(Text(why))
                case .loading: if !services.holdsSteps(of: session) { note(Text("正在从 Mac 读取").shimmering()) }
                case nil: EmptyView()
                }
            }
            .task {
                guard DebugHooks.stepOpen == calls.first, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
                open()
            }
            .onChange(of: item.detail) { if let detail = item.detail { land(.ready(detail), over: .missing(Self.late)) } }
            .onChange(of: item.calls) { if opened != nil { refresh() } }
            .task(id: fetching) { if let fetching { await fetch(fetching) } }
        } else {
            row(open: nil)
        }
    }

    private func note(_ text: some View) -> some View {
        text.font(Typography.caption).foregroundStyle(palette.ink3).padding(.vertical, Spacing.hair).noteGlyph(.indent).transition(.opacity)
    }

    /// 会话没在跑就没有：崩了、被杀的那一刻，对话里还不知道这一步的结果不会来了
    private var running: Date? { session.runtimeState.known?.isTurnRunning == true ? item.runningSince : nil }

    private func row(open: Bool?) -> some View {
        ToolRow(
            icon: RoundProcess.icon(item.kind), target: Text(item.target), truncation: item.kind == .command ? .tail : .middle, running: running != nil, wraps: titleIsCommand
        ) {
            if item.failed {
                Text("失败").font(Typography.caption).foregroundStyle(palette.failure)
            } else if item.added != nil || item.removed != nil {
                Text(Chat.diffLabel(added: item.added, removed: item.removed)).font(Typography.caption).foregroundStyle(palette.ink3)
            }
            StepTime(took: item.took ?? 0, runningSince: running)
            if let open { DisclosureChevron(open: open) } else if running != nil { DisclosureChevron(open: false).hidden() }
        }
        .contentShape(.rect)
    }

    private func open() {
        if let detail = atHand { return opened = .ready(detail) }
        opened = .loading
        fetching = UUID()
    }

    private func refresh() {
        if let detail = atHand, let shown = opened { return land(.ready(detail), over: shown) }
        opened = opened?.shown.map(Opened.refreshing) ?? .loading
        if asking != nil { behind = true } else { fetching = UUID() }
    }

    /// 不用再向 Mac 要的：记录上带着的，或这几次调用上次取回、还留在内存里的
    private var atHand: ToolCallDetail? { item.detail ?? item.calls.flatMap { services.fetchedStep($0, of: session) } }

    private func close() {
        fetching = nil
        behind = false
        opened = nil
    }

    private var titleIsCommand: Bool {
        opened?.shown?.command?.trimmingCharacters(in: .whitespacesAndNewlines) == item.target
    }

    private func beyondTitle(_ detail: ToolCallDetail) -> ToolCallDetail {
        var rest = detail
        if titleIsCommand { rest.command = nil }
        return rest
    }

    private static var late: String { String(localized: "详情没有同步，请再点一次") }

    private func land(_ fetched: Opened, over waited: Opened = .loading) {
        guard opened == .loading || opened?.refreshing == true || opened == waited else { return }
        withAnimation(Motion.glide) { opened = fetched }
    }

    private func fetch(_ id: UUID) async {
        asking = id
        let fetched: Result<ToolCallDetail?, any Error>
        do { fetched = .success(try await ask()) } catch { fetched = .failure(error) }
        if asking == id { asking = nil }
        if Task.isCancelled { return }
        if behind {
            behind = false
            if case .success(let detail?) = fetched { withAnimation(Motion.glide) { opened = .refreshing(detail) } }
            fetching = UUID()
            return
        }
        switch fetched {
        case .success(let detail?): land(.ready(detail))
        case .success(nil):
            guard (try? await Task.sleep(for: .seconds(10))) != nil else { return }
            land(.missing(Self.late))
        case .failure(let error): land(.missing(ShownText(error).text))
        }
    }

    /// 回答上的一步（与会话所在的 Mac 还是旧版时）交回空：详情随那条记录同步过来，在 `item.detail` 上落下
    private func ask() async throws -> ToolCallDetail? {
        #if os(macOS)
        if services.holdsSteps(of: session) {
            return try await AppServices.stepDetail(item.calls ?? [], of: session.sessionID, in: services.store, runtimes: services.runtimes)
        }
        #endif
        return try await services.fetchStep(index, calls: item.calls ?? [], of: message, in: session)
    }
}

extension StepRow.Opened {
    var shown: ToolCallDetail? {
        switch self {
        case .ready(let detail), .refreshing(let detail): detail
        case .loading, .missing: nil
        }
    }

    var refreshing: Bool { if case .refreshing = self { true } else { false } }
}

/// 一步或收成一行的几步用了多久；不到一秒的不写。在跑的一步一直走着
struct StepTime: View {
    let took: TimeInterval
    var runningSince: Date?
    @Environment(\.palette) private var palette

    var body: some View {
        Group {
            if let runningSince {
                LiveText(style: SessionClock.Elapsed(since: runningSince))
            } else if took >= 1 {
                Text(verbatim: SessionClock.took(took))
            }
        }
        .font(Typography.caption).foregroundStyle(palette.ink3).fixedSize()
    }
}

private struct StepDetail: View {
    let detail: ToolCallDetail
    @Environment(\.palette) private var palette
    @ScaledMetric(relativeTo: .caption) private var cap: CGFloat = 192

    var body: some View {
        NoteThread {
            VStack(alignment: .leading, spacing: Spacing.item) {
                if let command = detail.command {
                    Peek(cap: cap, from: .top) { Text(command).foregroundStyle(palette.ink).selectable() }
                }
                if let diff = detail.diff {
                    Peek(cap: cap, from: .top) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(Self.runs(diff).enumerated()), id: \.offset) { _, run in
                                Text(run.text).foregroundStyle(run.kind.changed ? palette.ink : palette.ink2).selectable()
                                    .padding(.horizontal, Spacing.item).padding(.vertical, Spacing.tight)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(run.kind.wash(palette))
                            }
                        }
                    }
                    .clipShape(.rect(cornerRadius: Radius.chip))
                }
                if !detail.output.isEmpty {
                    Peek(cap: cap, from: .bottom) {
                        VStack(alignment: .leading, spacing: Spacing.item) {
                            if detail.clipped { Text("更早的输出未显示").font(Typography.caption).foregroundStyle(palette.ink3) }
                            Text(detail.output).foregroundStyle(palette.ink2).selectable()
                        }
                    }
                }
            }
            .font(Typography.codeNote)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, Spacing.tight)
        }
    }

    private static func runs(_ diff: String) -> [(kind: UnifiedDiff.Line.Kind, text: String)] {
        let source = diff.hasPrefix("@@") || diff.hasPrefix("diff ") || diff.hasPrefix("--- ") ? diff : "@@\n" + diff
        var runs: [(kind: UnifiedDiff.Line.Kind, rows: [String])] = []
        for line in UnifiedDiff(source).lines {
            let row: String
            switch line.kind {
            case .file: continue
            case .hunk where runs.isEmpty: continue
            case .hunk: row = ""
            case .note: row = line.text
            case .context: row = "  " + line.text
            case .added, .removed: row = line.kind.sign + " " + line.text
            }
            let kind: UnifiedDiff.Line.Kind = line.kind.changed ? line.kind : .context
            if let last = runs.last, last.kind.sign == kind.sign { runs[runs.count - 1].rows.append(row) } else { runs.append((kind, [row])) }
        }
        return runs.map { ($0.kind, $0.rows.joined(separator: "\n")) }
    }
}

private struct Peek<Content: View>: View {
    let cap: CGFloat
    let from: VerticalEdge
    @ViewBuilder let content: Content

    #if os(macOS)
    @State private var beyond = Beyond()

    var body: some View {
        Capped(cap: cap, pin: nil) {
            ScrollView {
                content.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(from == .top ? .top : .bottom)
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Beyond.self) { geometry in
                Beyond(top: geometry.contentOffset.y > 1, bottom: geometry.contentOffset.y + geometry.containerSize.height < geometry.contentSize.height - 1)
            } action: { _, now in
                withAnimation(Motion.fade) { beyond = now }
            }
        }
        .fadesEdge(.top, when: beyond.top)
        .fadesEdge(.bottom, when: beyond.bottom)
    }

    private struct Beyond: Equatable {
        var top = false
        var bottom = false
    }
    #else
    @State private var long = false
    @State private var open = false

    var body: some View {
        Capped(cap: open ? .infinity : cap, pin: from) {
            content.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: Bool.self) { [cap] in $0.size.height > cap } action: { long = $0 }
        }
        .clipped()
        .contentShape(.rect)
        .fadesEdge(from == .top ? .bottom : .top, when: long && !open)
        .onTapGesture {
            guard long, !open else { return }
            withAnimation(Motion.glide) { open = true }
        }
    }
    #endif
}

private struct Capped: Layout {
    let cap: CGFloat
    let pin: VerticalEdge?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let full = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? full.width, height: min(full.height, cap))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let pin else { return subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
        let full = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        subviews[0].place(at: CGPoint(x: bounds.minX, y: pin == .top ? bounds.minY : bounds.maxY - full.height), proposal: ProposedViewSize(width: proposal.width, height: full.height))
    }
}
