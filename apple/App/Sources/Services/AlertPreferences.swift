#if os(macOS)
import CueStore

nonisolated struct AlertPreferences: Equatable, Sendable {
    private var off: Set<AlertKind>

    subscript(kind: AlertKind) -> Bool {
        get { !off.contains(Self.toggle(kind)) }
        set { if newValue { off.remove(Self.toggle(kind)) } else { off.insert(Self.toggle(kind)) } }
    }

    private static func toggle(_ kind: AlertKind) -> AlertKind { kind == .settled ? .awaitsReply : kind }

    private static let on = "on"

    init(stored: [String: Any]? = nil) {
        off = Set(AlertKind.allCases.filter { (stored?[$0.rawValue] as? [String: Any])?[Self.on] as? Bool == false })
    }

    var stored: [String: Any] {
        Dictionary(uniqueKeysWithValues: AlertKind.allCases.map { ($0.rawValue, [Self.on: self[$0]]) })
    }
}
#endif
