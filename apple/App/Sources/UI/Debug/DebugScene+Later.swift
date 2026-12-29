#if DEBUG
import CueStore

extension DebugScene {
    static func setAsideIfAsked(_ store: CueStore) async {
        guard let names = args.layoutOpts.later?.split(separator: ",").map(String.init) else { return }
        await running("放到稍后") {
            for work in try await store.cueTally().waitingWorks where names == ["all"] || work.sessions.contains(where: { names.contains($0.sessionID) }) {
                try await store.setLater(work.id, true)
            }
        }
    }
}
#endif
