#if os(macOS)
import Foundation

@Observable
final class SessionProjects {
    private(set) var byConnection: [String: UUID] = [:]
    @ObservationIgnored private let services: AppServices

    init(services: AppServices) {
        self.services = services
    }

    func refresh() async throws {
        var result: [String: UUID] = [:]
        for slot in services.bridge.slots {
            if let project = try await services.store.project(containing: slot.cwd) { result[slot.id] = project.id }
        }
        byConnection = result
    }
}
#endif
