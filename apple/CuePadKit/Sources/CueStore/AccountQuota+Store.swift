import Foundation

extension CueStore {
  public func accountQuotas(on host: String? = nil) throws -> [AccountQuota] {
    let all = try host.map { try select(AccountQuota.self, where: "hostID = ?", [$0], orderBy: "modifiedAt DESC, id") }
      ?? select(AccountQuota.self, orderBy: "modifiedAt DESC, id")
    let sources = Dictionary(grouping: all, by: { "\($0.hostID)/\($0.account?.source ?? "")" }).mapValues { peers in
      (hasCards: peers.contains { $0.account?.route != nil }, summary: peers.first { $0.account?.route == nil })
    }
    return all.compactMap { quota in
      guard let source = quota.account?.source, let state = sources["\(quota.hostID)/\(source)"] else { return quota }
      if quota.account?.route == nil { return state.hasCards ? nil : quota }
      guard let failure = state.summary, (failure.status == .failed || failure.status == .unsupported), failure.modifiedAt > quota.modifiedAt else { return quota }
      var failed = quota
      failed.status = failure.status
      failed.modifiedAt = failure.modifiedAt
      return failed
    }
  }

  public func retainQuotaSources(on host: String, live: [QuotaWitness]) throws {
    var candidates: [QuotaCandidate] = []
    for witness in live {
      for model in witness.models {
        let proof = witness.proofs.first { $0.provider == model.key.provider && $0.id == model.key.id }
        candidates.append(QuotaCandidate(provider: model.key.provider, account: model.account, proof: proof))
      }
      for proof in witness.proofs where !witness.models.contains(where: { $0.key.provider == proof.provider && $0.key.id == proof.id }) {
        candidates.append(QuotaCandidate(provider: proof.provider, account: nil, proof: proof))
      }
    }
    let online = Set(live.map(\.sessionID))
    for state in try select(SessionState.self, where: "hostID = ? AND \(WorkState.outsideSQL(WorkState.closed))", [host]) where !online.contains(state.sessionID) {
      var models = [state.model].compactMap { $0 }
      if let id = state.catalogID, let catalog = try agentCatalog(id) { models += catalog.models }
      candidates += models.map { QuotaCandidate(provider: $0.key.provider, account: $0.account, proof: nil) }
    }
    let proofs = candidates.compactMap(\.proof)
    guard !proofs.isEmpty else { return }
    try write {
      let quotas = try select(AccountQuota.self, where: "hostID = ?", [host]).filter { $0.reporter == .pi }
      var owners: [String: Set<String>] = [:]
      let recorded = try sourceOwners(on: host)
      for quota in quotas where quota.account?.route == nil {
        if let source = quota.account?.source { owners[source, default: []].formUnion([quota.provider] + Array((recorded[quota.id] ?? [:]).keys)) }
      }
      for proof in proofs { if let source = proof.account.source { owners[source, default: []].insert(proof.provider) } }
      for quota in quotas {
        guard let account = quota.account else { try db.run("DELETE FROM accountQuotas WHERE id = ?", [quota.id]); continue }
        let mine = candidates.filter { candidate in
          if let source = account.source { return owners[source]?.contains(candidate.provider) == true }
          return candidate.provider == quota.provider
        }
        let valid = mine.contains { candidate in
          guard account.scope != nil else {
            return candidate.account?.scope == nil && candidate.account?.kind == account.kind && !Self.proves(proofs, quota.provider, account.kind, since: quota.evidencedAt)
          }
          guard let proof = candidate.proof else { return true }
          if let source = account.source { return proof.account.source == source || proof.at < quota.evidencedAt }
          return proof.account.source == nil && proof.account.matches(account) || proof.at < quota.evidencedAt
        }
        if !valid { try db.run("DELETE FROM accountQuotas WHERE id = ?", [quota.id]) }
      }
    }
  }

  @discardableResult
  public func recordQuota(_ report: QuotaReport, host: String, proofs: [PiProof] = []) throws -> Bool {
    try write { try applyQuota(report, host: host, proofs: proofs) }
  }

  private func applyQuota(_ report: QuotaReport, host: String, proofs: [PiProof]) throws -> Bool {
    guard let source = report.account.source, report.account.route == nil else { return try applyReport(report, host: host, proofs: proofs) }
    let id = AccountQuota.recordID(provider: report.provider, host: host, account: report.account)
    var removed = false
    for other in try select(AccountQuota.self, where: "hostID = ?", [host]) where other.id != id && other.account?.route == nil
      && (other.account?.source == source || other.account?.source == nil && other.account?.kind == report.account.kind && other.account?.scope == report.account.scope) {
      try db.run("DELETE FROM accountQuotas WHERE id = ?", [other.id])
      removed = true
    }
    let wrote = try applyReport(report, host: host, proofs: proofs) || removed
    guard let owners = report.owners else { return wrote }
    return try mergeOwners(owners, into: id, kind: report.account.kind, host: host) || wrote
  }

  private func applyReport(_ report: QuotaReport, host: String, proofs: [PiProof]) throws -> Bool {
    let id = AccountQuota.recordID(provider: report.provider, host: host, account: report.account)
    let existing = try find(AccountQuota.self, id)
    if let start = report.requestedAt, let previous = existing?.requestedAt, start < previous { return false }
    var removed = false
    if report.account.route == nil {
      let unresolved = AccountQuota.recordID(provider: report.provider, host: host, account: ModelAccount(kind: report.account.kind))
      if report.account.scope == nil {
        let since = report.status == .failed ? report.requestedAt : nil
        if try hasProvenPeer(of: report, on: host, since: since) || Self.proves(proofs, report.provider, report.account.kind, since: since ?? .distantPast) { return false }
      } else if let start = report.requestedAt, let pending = try find(AccountQuota.self, unresolved), pending.requestedAt.map({ $0 <= start }) ?? true {
        try db.run("DELETE FROM accountQuotas WHERE id = ?", [unresolved])
        removed = true
      }
    }
    for var account in report.accounts ?? [] {
      guard account.account.source == report.account.source, account.account.route != nil else { continue }
      account.requestedAt = report.requestedAt
      removed = try applyQuota(account, host: host, proofs: proofs) || removed
    }
    if let scopes = report.activeScopes, let source = report.account.source {
      for old in try select(AccountQuota.self, where: "hostID = ?", [host])
        where old.account?.source == source && old.account?.route != nil && !scopes.contains(old.account?.scope ?? "") {
        try db.run("DELETE FROM accountQuotas WHERE id = ?", [old.id])
        removed = true
      }
    }
    let current = try select(AccountQuota.self, where: "hostID = ?", [host], orderBy: "modifiedAt DESC, id", limit: 1).first
    let now = max(stamp, current?.modifiedAt.addingTimeInterval(AccountQuota.updateStep) ?? .distantPast)
    let status = report.status == .unobserved && !report.complete ? existing?.status ?? .unobserved : report.status
    let details = report.status == .observed && report.complete ? report.details : report.details ?? existing?.details
    let windows = report.status == .observed ? report.merged(into: existing?.windows ?? []) : existing?.windows ?? []
    let observedAt = report.status == .observed ? report.observedAt ?? now : existing?.observedAt
    if let existing, existing.status == status, existing.account == report.account, existing.details == details, report.activeScopes == nil, !Self.changedMeaningfully(existing.windows, windows),
      now.timeIntervalSince(existing.modifiedAt) < AccountQuota.touchAfter,
      observedAt == existing.observedAt || observedAt?.timeIntervalSince(existing.observedAt ?? .distantPast) ?? 0 < AccountQuota.touchAfter
    {
      if let start = report.requestedAt, start != existing.requestedAt { try db.run("UPDATE accountQuotas SET requestedAt = ? WHERE id = ?", [start, id]) }
      return removed
    }
    let quota = AccountQuota(
      id: id, provider: report.provider, hostID: host, windows: windows, createdAt: existing?.createdAt ?? now, modifiedAt: now,
      account: report.account, status: status, observedAt: observedAt, details: details, requestedAt: report.requestedAt ?? existing?.requestedAt)
    if existing == nil {
      try insert(quota)
    } else {
      try db.run(
        "UPDATE accountQuotas SET windows = ?, modifiedAt = ?, status = ?, observedAt = ?, account = ?, details = ?, requestedAt = ? WHERE id = ?",
        [JSONColumn.encode(windows), now, status.rawValue, observedAt, JSONColumn.encode(report.account), details.map(JSONColumn.encode), quota.requestedAt, id])
    }
    return true
  }

  private static func proves(_ proofs: [PiProof], _ provider: String, _ kind: ModelAccount.Kind, since: Date) -> Bool {
    proofs.contains { $0.provider == provider && $0.account.kind == kind && $0.at >= since }
  }

  private func hasProvenPeer(of report: QuotaReport, on host: String, since start: Date?) throws -> Bool {
    let owners = try sourceOwners(on: host)
    return try select(AccountQuota.self, where: "hostID = ?", [host]).contains { peer in
      guard peer.account?.route == nil, peer.account?.scope != nil, peer.account?.kind == report.account.kind else { return false }
      if let at = owners[peer.id]?[report.provider], start.map({ at >= $0 }) ?? true { return true }
      guard peer.provider == report.provider, peer.account?.source == nil || start == nil else { return false }
      guard let start else { return true }
      return peer.requestedAt.map { $0 >= start } ?? false
    }
  }

  private func sourceOwners(on host: String) throws -> [UUID: [String: Date]] {
    let rows = try db.query("SELECT id, owners FROM accountQuotas WHERE hostID = ? AND owners IS NOT NULL", [host]) { ($0.uuid(0), $0.text(1)) }
    return Dictionary(rows.map { ($0.0, Self.decodeOwners($0.1)) }, uniquingKeysWith: { $1 })
  }

  private func mergeOwners(_ owners: [String: Date], into id: UUID, kind: ModelAccount.Kind, host: String) throws -> Bool {
    guard !owners.isEmpty, let text = try db.first("SELECT owners FROM accountQuotas WHERE id = ?", [id], { $0.textOrNil(0) }) else { return false }
    let merged = (text.map(Self.decodeOwners) ?? [:]).merging(owners, uniquingKeysWith: max)
    try db.run("UPDATE accountQuotas SET owners = ? WHERE id = ?", [Self.encodeOwners(merged), id])
    var removed = false
    for (provider, at) in owners {
      let unresolved = AccountQuota.recordID(provider: provider, host: host, account: ModelAccount(kind: kind))
      guard let pending = try find(AccountQuota.self, unresolved), pending.requestedAt.map({ $0 <= at }) ?? true else { continue }
      try db.run("DELETE FROM accountQuotas WHERE id = ?", [unresolved])
      removed = true
    }
    return removed
  }

  private static func decodeOwners(_ text: String) -> [String: Date] {
    ((try? JSONDecoder().decode([String: Double].self, from: Data(text.utf8))) ?? [:]).mapValues(Date.init(timeIntervalSince1970:))
  }

  private static func encodeOwners(_ owners: [String: Date]) -> String {
    String(decoding: (try? JSONEncoder().encode(owners.mapValues(\.timeIntervalSince1970))) ?? Data("{}".utf8), as: UTF8.self)
  }

  private static func changedMeaningfully(_ old: [QuotaWindow], _ new: [QuotaWindow]) -> Bool {
    guard old.count == new.count else { return true }
    func percent(_ window: QuotaWindow) -> Int { Int((window.used * 100).rounded()) }
    return zip(old, new).contains { old, new in
      old.id != new.id || percent(old) != percent(new) || old.isBinding != new.isBinding
        || abs(old.resetsAt.timeIntervalSince(new.resetsAt)) > AccountQuota.resetTolerance
    }
  }

  /// 没接入的家报过的额度删掉（这台 Mac 上的）：额度的去留跟着报它的那一家的接入走
  public func forgetQuotas(exceptConnected connected: Set<AgentKind>, on host: String) throws {
    try write {
      for quota in try select(AccountQuota.self, where: "hostID = ?", [host]) where !connected.contains(quota.reporter) {
        try db.run("DELETE FROM accountQuotas WHERE id = ?", [quota.id])
      }
    }
  }

  public func requestQuotaRefresh(on host: String) throws -> DeliveryRequest {
    let mode = DeliveryMode.quota
    if let open = try select(DeliveryRequest.self, where: "mode = ? AND status IN (\(DeliveryStatus.openSQL))", [mode.rawValue]).first(where: { $0.hostID == host && Speech.trip($0, at: .always(at: timing.now())).inTransit }) {
      return open
    }
    return try requestDelivery(mode.rawValue, to: SendTarget(kind: .mac, name: "CuePad", ref: nil), on: host, mode: mode)
  }
}

public struct QuotaWitness: Sendable {
  public var sessionID: String
  public var models: [ModelOption]
  public var proofs: [PiProof]

  public init(sessionID: String, models: [ModelOption], proofs: [PiProof]) {
    self.sessionID = sessionID
    self.models = models
    self.proofs = proofs
  }
}

private struct QuotaCandidate {
  let provider: String
  let account: ModelAccount?
  let proof: PiProof?
}
