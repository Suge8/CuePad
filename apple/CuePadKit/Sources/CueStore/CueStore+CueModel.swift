import Foundation

extension CueStore {
  public func cueModelKey(_ ref: String, of kind: AgentKind, host: String, session: String? = nil) throws -> ModelKey {
    let key = try kind.requiredModelKey(ref)
    let models = try session.flatMap { try sessionState($0) }.flatMap(catalog(of:))?.models ?? macAgents(on: host).agent(kind)?.models ?? []
    guard models.isEmpty || models.contains(where: { $0.key == key }) else {
      throw CueStoreError.unknownModel(agent: kind.name, model: ref, choices: models.map { kind.modelRef($0.key) })
    }
    return key
  }

  public func cueConfig(model: String?, thinking: ThinkingLevel?, of sessionID: String, host: String) throws -> SessionConfig? {
    guard model != nil || thinking != nil else { return nil }
    let agent = try sessionState(sessionID)?.agent.known ?? .pi
    return SessionConfig(model: try model.map { try cueModelKey($0, of: agent, host: host, session: sessionID) }, thinking: thinking)
  }
}
