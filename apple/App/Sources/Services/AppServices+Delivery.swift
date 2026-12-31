import CueStore
import Foundation

extension AppServices {
    func withdraw(_ said: Said) async throws {
        switch said {
        case .request(let request) where [.known(.failed), .known(.unconfirmed)].contains(request.status):
            guard try await store.withdrawFailedDelivery(request.id) else { throw SendError.alreadyHanded }
        case .request(let request):
            if try await !store.withdrawDelivery(request.id, locallyOn: speech.localHost) {
                guard request.status == .known(.preparing) else { throw SendError.alreadyHanded }
                try await withdrawRemotely(request.id, on: request.hostID)
                try await store.deleteDelivery(request.id)
            }
        case .cue(let message, _):
            guard try await store.withdrawCueMessage(message.id) else { throw SendError.alreadyHeard }
        }
    }

    private func withdrawRemotely(_ id: UUID, on host: String) async throws {
        var withdrawal: DeliveryRequest?
        let result: DeliveryRequest
        do {
            result = try await awaitOutcome(onTimeout: SendError.withdrawalPending) {
                try await request(on: host) {
                    guard let written = try await store.requestDeliveryWithdrawal(id) else { throw SendError.alreadyHanded }
                    withdrawal = written
                    return written
                }
            }
        } catch SendError.withdrawalPending {
            if let withdrawal, try await store.withdrawDelivery(withdrawal.id) { throw SendError.alreadyHanded }
            throw SendError.withdrawalPending
        }
        guard result.status == .known(.succeeded) else { throw SendError.alreadyHanded }
    }

    func awaitOutcome(onTimeout: SendError, _ write: () async throws -> DeliveryRequest) async throws -> DeliveryRequest {
        let deadline = timing.now().addingTimeInterval(Speech.receiptLimit)
        let request = try await write()
        return try await withThrowingTaskGroup(of: DeliveryRequest.self) { [store, timing] group in
            group.addTask { try await store.outcome(of: request) }
            group.addTask {
                try await timing.sleepUntil(deadline)
                throw onTimeout
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    func request(on host: String, _ write: () async throws -> DeliveryRequest) async throws -> DeliveryRequest {
        try await requireAwake(host)
        return try await write()
    }

    /// 发给那台 Mac 之前：它关了手机遥控（`RemoteControl`）就不发；它离线就先拉一次，确认还离线才不发。
    func requireAwake(_ host: String) async throws {
        try await requireRemote(host)
        guard try await store.macOff(host, at: speech) != nil else { return }
        await syncing.syncNow()
        if let mac = try await store.macOff(host, at: speech) { throw SendError.macOff(mac) }
    }

    func requireRemote(_ host: String) async throws {
        if !speech.isLocal(host), let mac = try await store.remoteOffMac(host) { throw SendError.remoteOff(mac) }
    }

    func configure(_ config: SessionConfig, for session: SessionAddress) async throws -> DeliveryRequest {
        try await request(on: session.host) { try await store.requestConfig(config, to: session.target, on: session.host) }
    }

    @discardableResult
    func rename(_ session: SessionState, to name: String) async throws -> DeliveryRequest {
        guard let name = SessionRename.clean(name) else { throw CueStoreError.blankDeliveryContent }
        return try await configure(SessionConfig(name: name), for: SessionAddress(session))
    }

    func end(_ session: SessionState) async throws -> DeliveryRequest {
        try await request(on: session.hostID) { try await store.requestEnd(of: session.target, on: session.hostID) }
    }

    func stop(_ session: SessionAddress) async throws -> DeliveryRequest {
        try await request(on: session.host) { try await store.requestStop(of: session.target, on: session.host) }
    }

    func retry(_ session: SessionState) async throws -> DeliveryRequest {
        try await request(on: session.hostID) { try await store.requestRetry(of: session) }
    }

    func launchSession(
        in project: UUID, prompt: String?, title: String, on host: String, card: UUID?, agent: AgentKind,
        model: ModelKey? = nil, thinking: ThinkingLevel? = nil, fast: Bool = false, intent: SessionLaunchIntent = .new, as id: UUID = UUID()
    ) async throws -> SessionLaunch {
        let token = UUID().uuidString
        let request = try await request(on: host) {
            try await store.requestLaunch(
                LaunchRequest(project: project, prompt: prompt, token: token, agent: agent, model: model, thinking: thinking, fast: fast),
                title: title, on: host, card: card, intent: intent, id: id)
        }
        return SessionLaunch(request: request.id, token: token)
    }

    func requestBind(_ bind: BindRequest, title: String, on host: String) async throws -> DeliveryRequest {
        try await request(on: host) { try await store.requestBind(bind, title: title, on: host) }
    }

    /// 到那台 Mac 上登录。`code`：登录页给的码
    func requestLogin(_ source: Fault.Source, code: String? = nil, on host: String) async throws -> LoginPage? {
        let result = try await awaitOutcome(onTimeout: SendError.noReply) {
            try await request(on: host) { try await store.requestLogin(LoginRequest(source: source, code: code), on: host) }
        }
        try result.requireDone()
        return result.login?.page
    }

    func requestTidy(_ orders: [TidyOrder], on host: String) async throws -> DeliveryRequest {
        try await request(on: host) { try await store.requestTidy(orders, on: host) }
    }

    /// 那台 Mac 没开也照发，在 iCloud 里等它（`DeliveryMode.timeless`）
    func requestLibraryEdit(_ edit: LibraryEdit, title: String, on host: String) async throws -> DeliveryRequest {
        try await requireRemote(host)
        return try await store.requestLibraryEdit(edit, title: title, on: host)
    }

    func requestTranscript(of session: SessionState) async throws -> DeliveryRequest {
        try await request(on: session.hostID) { try await store.requestTranscript(of: session) }
    }
}

nonisolated extension SessionState {
    var target: SendTarget { SendTarget(kind: .piSession, name: title, ref: sessionID) }
}

nonisolated extension DeliveryRequest {
    /// 有了结果之后：办成了才往下走，没办成、说不准办没办成都抛出原因。
    func requireDone() throws {
        if let failure { throw SendError.notDelivered(failure) }
        if status != .known(.succeeded) { throw SendError.unconfirmed(reason?.text ?? Speech.unconfirmedReason.text) }
    }
}
