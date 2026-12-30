import CueStore
import Observation

/// 同 App 的那一份（`App/AppGroup/Observation.swift`）。
enum Observation {
  typealias ObservationRegistrar = SettledRegistrar
  typealias Observable = SystemObservable
}

typealias SystemObservable = Observable
