#if os(macOS)
import CueStore
import CueBridge

nonisolated enum DeliveryRefusal {
    static func afterStarting(_ outcome: DeliveryOutcome) -> DeliveryOutcome {
        switch outcome {
        case .failed(let reason): .unconfirmed(reason)
        case .confirming(let verify): .confirming { afterStarting(await verify($0)) }
        default: outcome
        }
    }

    static func outcome(_ mode: Open<DeliveryMode>, _ error: any Error) -> DeliveryOutcome {
        definitelyNotHanded(mode, error) ? .failed(ShownText(error)) : .unconfirmed(ShownText(error))
    }

    static func definitelyNotHanded(_ mode: Open<DeliveryMode>, _ error: any Error) -> Bool {
        if let mode = mode.known, DeliveryMode.byMac.contains(mode) { return true }
        return switch error {
        case is SendError: true
        case let error as BridgeError: error.definitelyNotHanded
        case PiHostError.notConnected: mode != .known(.start)
        case PiHostError.exited: true
        case AgentRuntimeError.notInstalled, AgentRuntimeError.openElsewhere: true
        default: false
        }
    }

}
#endif
