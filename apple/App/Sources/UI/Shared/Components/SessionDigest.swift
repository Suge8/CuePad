import CueStore
import enum CueStore.Table
import SwiftUI

nonisolated struct SessionDigest: Sendable, Equatable {
    /// 照哪条会话读的（`SessionState.id`）：还没有对话的任务有了会话，同一页接着读那条会话，之前读的不算
    let id: UUID
    var session: SessionState?
    var project: Project?
    var deliveries: [DeliveryRequest] = []
    /// 开出这条会话的那一句，还没落进对话（`CueStore.opening`）
    var opening: DeliveryRequest?
    var messages: [ChatMessage] = []
    var previews: [PreviewItem] = []
    var origins: [UUID: DeliveryOrigin] = [:]
    var callers: [String: String] = [:]
    /// 这条会话叫别的 Agent 来帮忙的每一次
    var calls: [HelperCall] = []
    /// 会话所在的 Mac 上能点名的几家
    var agents: [AgentKind] = []
    var catalog: AgentCatalog?
    var defaultModel: ModelOption?
    var task: SessionTask?
    /// 它那件事分了几步时，各步与它在做第几步
    var steps: TaskSteps?
    /// 在这条对话里做完的别的事
    var finished: [FinishedTask] = []
    var tier: CueTier?

    /// 对它说的、还没落进对话的都在里面
    var spoken: [DeliveryRequest] { (opening.map { [$0] } ?? []) + deliveries }

    func fetchingTranscript(at moment: Speech.Moment) -> Bool {
        deliveries.contains { $0.mode == .known(.transcript) && Speech.trip($0, at: moment).inTransit }
    }

    func name(at moment: Speech.Moment) -> TaskName? {
        session.map { TaskName(task, session: $0.title(renamedBy: DeliveryRequest.latestRename(in: deliveries), at: moment)).or(place: $0.place(in: project)) }
    }

    var delivery: DeliveryRequest? { deliveries.last { $0.mode.known.map(DeliveryMode.toSession.contains) == true } }

    func undelivered(at moment: Speech.Moment) -> Int { Speech.undelivered(deliveries, at: moment) }

    func config(at moment: Speech.Moment) -> ConfigShown {
        let requests = deliveries.filter { $0.config.map { $0.model != nil || $0.thinking != nil || $0.fast != nil } == true }
        func flying(_ carries: (SessionConfig) -> Bool) -> SessionConfig? {
            guard let request = requests.last(where: { $0.config.map(carries) == true }), Speech.trip(request, at: moment).awaitingResult else { return nil }
            return request.config
        }
        let listed = session?.model.map { model in catalog?.models.option(model.key) ?? model }
        let model = flying { $0.model != nil }?.model.flatMap { key in catalog?.models.first { $0.key == key } } ?? listed ?? defaultModel
        let thinking = (flying { $0.thinking != nil }?.thinking ?? session?.thinking?.known).map { $0.clamped(to: model?.thinkingLevels ?? []) }
        let fast = flying { $0.fast != nil }?.fast ?? session?.fast
        let pending = requests.contains { Speech.trip($0, at: moment).awaitingResult }
        return ConfigShown(model: model, thinking: thinking, fast: fast, context: session?.context, pending: pending, failure: failure(of: requests.last, at: moment))
    }

    private func failure(of request: DeliveryRequest?, at moment: Speech.Moment) -> String? {
        guard let request, let wanted = request.config, case .failed(let failure) = Speech.trip(request, at: moment),
              !request.isFromCue, request.id == deliveries.last?.id else { return nil }
        let name = wanted.model.map { key in catalog?.models.first { $0.key == key }?.name ?? key.id } ?? wanted.thinking.map { String(localized: "思考 \($0.label)") }
        return name.map { String(localized: "更换 \($0) 失败：\(failure.text)") } ?? String(localized: "更换失败：\(failure.text)")
    }

    static func read(_ id: UUID, sessionID: String?, from store: isolated CueStore) throws -> SessionDigest {
        let item = try store.sessionItem(id)
        let session = item?.state
        let ref = session?.sessionID ?? sessionID
        let messages = try ref.map { try store.chatMessages(of: $0) } ?? []
        // 最新那条的过程在这里先解开：摆它的主线程拿到的就是解好的，跑了几小时的一轮要解几十毫秒
        _ = messages.last { $0.role == .known(.pi) }?.tools
        let deliveries = try ref.map { try store.deliveryRequests(toSession: $0) } ?? []
        let origins = try messages.isEmpty ? [:] : store.deliveryOrigins(among: messages.compactMap(\.deliveryID))
        return SessionDigest(
            id: id, session: session,
            project: try session?.projectID.flatMap { try store.project($0) },
            deliveries: deliveries,
            opening: try session.flatMap { try store.opening(of: $0) },
            messages: messages,
            previews: try ref.map { try store.previews(of: $0) } ?? [],
            origins: origins,
            callers: try store.sessionNames(Set(origins.values.compactMap(\.caller) + deliveries.compactMap(\.caller))),
            calls: try ref.map { try store.calls(by: $0) } ?? [],
            agents: try session.map { try store.callable(from: $0) } ?? [],
            catalog: try session.flatMap { try store.catalog(of: $0) },
            defaultModel: try session.flatMap { try $0.model == nil ? store.defaultModel(of: $0) : nil },
            task: item?.task,
            steps: try (item?.task).flatMap { try store.steps(of: $0) },
            finished: try ref.map { try store.finishedTasks(in: $0, titled: item?.task?.leaf) } ?? [],
            tier: try session.flatMap { session in
                try session.calledBy != nil || store.cueProfile()?.activeHost == nil ? nil : store.chosenTiers()[session.sessionID] ?? .yours
            })
    }
}

nonisolated struct ConfigShown: Equatable {
    var model: ModelOption?
    var thinking: ThinkingLevel?
    var fast: Bool? = nil
    var context: ContextUsage?
    var pending: Bool
    var failure: String?
}

struct Callout<Accessory: View>: View {
    let status: SessionShown.Status
    let text: String
    @ViewBuilder var accessory: Accessory
    @Environment(\.palette) private var palette

    init(_ status: SessionShown.Status, text: String, @ViewBuilder accessory: () -> Accessory) {
        self.status = status
        self.text = text
        self.accessory = accessory()
    }

    /// 停在回复框上的卡有高度上限（`RiseLayout`）：问题长、字号大时卡停在上限、里面滚，不往上压到页头。
    var body: some View {
        ScrollCap { ScrollView { content }.scrollBounceBehavior(.basedOnSize) }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockedPaper().containerShape(.rect(cornerRadius: Radius.field))
        .accessibilityElement(children: Accessory.self == EmptyView.self ? .combine : .contain)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Spacing.group) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                StateSign(shown: SessionShown(status: status))
                Text(verbatim: text).foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .alwaysSelectable()
            }
            .font(Typography.body)
            accessory
        }
        .padding(Spacing.block)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 按里面内容的高排，给的高放不下就停在给的高、里面滚。
struct ScrollCap: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: min(ideal.height, proposal.height ?? .infinity))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

extension Callout where Accessory == EmptyView {
    init(_ status: SessionShown.Status, text: String) {
        self.init(status, text: text) { EmptyView() }
    }
}

struct SessionElapsed: View {
    let shown: SessionShown
    var font: Font = Typography.meta
    var style = SessionClock.Style.list
    @Environment(\.palette) private var palette

    var body: some View {
        if let clock = shown.clock {
            LiveText(style: clock.live(style))
                .font(font)
                .foregroundStyle(palette.ink3)
        }
    }
}

