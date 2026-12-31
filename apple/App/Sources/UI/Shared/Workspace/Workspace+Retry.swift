import CueStore
import Foundation

extension Workspace {
    @discardableResult
    func retry(_ session: SessionState) -> Task<Void, Never> {
        Task {
            do { _ = try await services.retry(session) } catch { fail(error) }
        }
    }

    /// 换个模型接着做：那台 Mac 照先后办，换好了才重来
    func retry(_ session: SessionState, with model: ModelKey) {
        attempt {
            _ = try await self.services.configure(SessionConfig(model: model), for: SessionAddress(session))
            _ = try await self.services.retry(session)
        }
    }
}
