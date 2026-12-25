import CueStore
import enum CueStore.Table
import SwiftUI

nonisolated struct SessionDigest: Sendable, Equatable {
    var session: SessionState?
    var project: Project?
    var deliveries: [DeliveryRequest]
    var messages: [ChatMessage] = []
    var previews: [PreviewItem] = []
    var origins: [UUID: DeliveryOrigin] = [:]
    var askers: [String: String] = [:]
    /// 这条会话叫别的 Agent 来帮忙的每一次
    var calls: [HelperCall] = []
    /// 会话所在的 Mac 上能点名的几家
    var agents: [AgentKind] = []
    var catalog: AgentCatalog?
    var defaultModel: ModelOption?
    var task: SessionTask?
    var tier: CueTier?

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
        let listed = session?.model.map { model in catalog?.models.first { $0.key == model.key } ?? model }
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
        return name.map { String(localized: "没换成 \($0)：\(failure.text)") } ?? String(localized: "没换成：\(failure.text)")
    }

    static func read(_ id: UUID, sessionID: String?, from store: isolated CueStore) throws -> SessionDigest {
        let item = try store.sessionItem(id)
        let session = item?.state
        let ref = session?.sessionID ?? sessionID
        let messages = try ref.map { try store.chatMessages(of: $0) } ?? []
        let deliveries = try ref.map { try store.deliveryRequests(toSession: $0) } ?? []
        let origins = try messages.isEmpty ? [:] : store.deliveryOrigins(among: messages.compactMap(\.deliveryID))
        return SessionDigest(
            session: session,
            project: try session?.projectID.flatMap { try store.project($0) },
            deliveries: deliveries,
            messages: messages,
            previews: try ref.map { try store.previews(of: $0) } ?? [],
            origins: origins,
            askers: try store.sessionNames(Set(origins.values.compactMap(\.asker) + deliveries.compactMap(\.asker))),
            calls: try ref.map { try store.calls(by: $0) } ?? [],
            agents: try session.map { try store.callable(from: $0) } ?? [],
            catalog: try session.flatMap { try store.catalog(of: $0) },
            defaultModel: try session.flatMap { try $0.model == nil ? store.defaultModel(of: $0) : nil },
            task: item?.task,
            tier: try session.flatMap { session in
                try session.calledBy != nil || store.cueProfile()?.activeHost == nil ? nil : CueTier.of(session, chosen: store.chosenTiers())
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
    var docked = false
    @ViewBuilder var accessory: Accessory
    @Environment(\.palette) private var palette

    init(_ status: SessionShown.Status, text: String, docked: Bool = false, @ViewBuilder accessory: () -> Accessory) {
        self.status = status
        self.text = text
        self.docked = docked
        self.accessory = accessory()
    }

    /// 停在回复框上的卡有高度上限（`RiseLayout`）：问题长、字号大时卡停在上限、里面滚，不往上压到页头。
    var body: some View {
        ScrollCap { ScrollView { content }.scrollBounceBehavior(.basedOnSize) }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CalloutSurface(docked: docked))
        .accessibilityElement(children: Accessory.self == EmptyView.self ? .combine : .contain)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Spacing.group) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                StateDot(shown: SessionShown(status: status))
                Text(verbatim: text).foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .alwaysSelectable()
            }
            .font(status == .asking ? Typography.title : Typography.body)
            accessory
        }
        .padding(Spacing.block)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 按里面内容的高排，给的高放不下就停在给的高、里面滚。
private struct ScrollCap: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: min(ideal.height, proposal.height ?? .infinity))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

extension Callout where Accessory == EmptyView {
    init(_ status: SessionShown.Status, text: String, docked: Bool = false) {
        self.init(status, text: text, docked: docked) { EmptyView() }
    }
}

private struct CalloutSurface: ViewModifier {
    let docked: Bool

    func body(content: Content) -> some View {
        if docked {
            content.dockedPaper().containerShape(.rect(cornerRadius: Radius.field))
        } else {
            content.paper().containerShape(.rect(cornerRadius: Radius.card))
        }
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

