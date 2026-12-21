import CueStore
import Foundation

nonisolated enum SessionRename {
    static func clean(_ name: String) -> String? {
        let name = name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    static func isPending(_ request: DeliveryRequest?, at moment: Speech.Moment) -> Bool {
        guard let request, request.isRename else { return false }
        return Speech.trip(request, at: moment).inTransit
    }

    static func failed(_ request: DeliveryRequest?, seen: Date?, at moment: Speech.Moment) -> Bool {
        guard let request, request.isRename, let failedAt = Speech.failedAt(request, at: moment) else { return false }
        return (seen ?? .distantPast) <= failedAt
    }
}
