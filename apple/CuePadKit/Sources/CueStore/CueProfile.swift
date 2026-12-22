import Foundation

public struct CueProfile: Equatable, Sendable {
  public var name: String
  public var hostID: String?
  public var runtime: Open<AgentKind>
  public var model: String?
  public var effort: Open<ThinkingLevel>?
  public var fast: Bool
  public var voice: Open<CueVoice>
  public var enabledAt: Date?
  public var modifiedAt: Date

  public var activeHost: String? { enabledAt == nil ? nil : hostID }

  /// 经 `mac` 打电话用什么声音：选了系统语音，或那台 Mac 用不了 Codex，是系统语音；其余是选的音色，认不出的按默认。
  /// Mac、手机、设置页都问这里。
  public func callVoice(on mac: MacAgents?) -> CueVoice {
    if voice.known == .system || mac?.callsWithCodex == false { .system } else { codexVoice }
  }

  /// 走 Codex 时的音色。选了系统语音还走到这里的是旧版手机打来的，用默认音色
  public var codexVoice: CueVoice { voice.known.flatMap { $0 == .system ? nil : $0 } ?? .default }

  public func onDuty(_ state: CueState?, hostOnline: Bool) -> Bool { activeHost != nil && hostOnline && state?.state != .known(.error) }

  public static let defaultName = "Cue"
  public static let recordID = DeterministicID.uuid("cue-profile")
  public static var syncRecordName: String { recordID.uuidString.lowercased() }

  public init(
    name: String = CueProfile.defaultName, hostID: String? = nil, runtime: Open<AgentKind> = .known(.pi), model: String? = nil,
    effort: Open<ThinkingLevel>? = .known(.low), fast: Bool = false, voice: Open<CueVoice> = .known(.default), enabledAt: Date? = nil, modifiedAt: Date = .distantPast
  ) {
    self.name = name
    self.hostID = hostID
    self.runtime = runtime
    self.model = model
    self.effort = effort
    self.fast = fast
    self.voice = voice
    self.enabledAt = enabledAt
    self.modifiedAt = modifiedAt
  }
}

extension CueProfile: Record {
  static let table = Table.cueProfile
  static let columns = RecordColumns<CueProfile>(
    .id(\.rowID), .encrypted("name", \.name), .plain("hostID", \.hostID), .plain("runtime", \.runtime), .encrypted("model", \.model),
    .encrypted("effort", \.effort), .encrypted("fast", \.fast, nullable: true), .plain("enabledAt", \.enabledAt),
    .plain("modifiedAt", \.modifiedAt), .encrypted("voice", \.voice, nullable: true),
  )

  private var rowID: UUID { Self.recordID }

  init(row: RecordRow<CueProfile>) {
    let name = row[\.name].trimmingCharacters(in: .whitespacesAndNewlines)
    self.init(
      name: name.isEmpty ? Self.defaultName : name, hostID: row[\.hostID], runtime: row[\.runtime], model: row[\.model], effort: row[\.effort],
      fast: row.optional(\.fast) ?? false, voice: row.optional(\.voice) ?? .known(.default), enabledAt: row[\.enabledAt],
      modifiedAt: row[\.modifiedAt])
  }
}

public enum CueEnableError: LocalizedError, Equatable {
  case noRuntime(cue: String, why: String)
  case runsElsewhere(String)
  case unsynced
  case noMac

  public var errorDescription: String? {
    switch self {
    case .noRuntime(let cue, let why): String(localized: "没有能当 \(cue) 的 Agent：\(why)")
    case .runsElsewhere(let name): String(localized: "正在「\(name)」上运行，改过来要先确认")
    case .unsynced: String(localized: "还没和 iCloud 同步完")
    case .noMac: String(localized: "还没有哪台 Mac 可以运行 Cue")
    }
  }
}
