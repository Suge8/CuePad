#if os(macOS)
import CueStore

nonisolated struct AlertPreferences: Equatable, Sendable {
    private var off: Set<AlertKind>

    subscript(kind: AlertKind) -> Bool {
        get { !off.contains(kind.toggle) }
        set { if newValue { off.remove(kind.toggle) } else { off.insert(kind.toggle) } }
    }

    private static let on = "on"

    init(stored: [String: Any]? = nil) {
        off = Set(AlertKind.allCases.filter { (stored?[$0.rawValue] as? [String: Any])?[Self.on] as? Bool == false })
    }

    var stored: [String: Any] {
        Dictionary(uniqueKeysWithValues: AlertKind.allCases.map { ($0.rawValue, [Self.on: self[$0]]) })
    }
}
#endif
