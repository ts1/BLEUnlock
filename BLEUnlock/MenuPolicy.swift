// A fresh reading in the hysteresis band can still be undecided. Never
// display a cached reading after a signal loss or a radio outage.
enum PanelSignal: Equatable {
    case unavailable, unconfigured, waiting, lost
    case nearby(Int), away(Int), undecided(Int)

    init(powered: Bool, selected: Bool, state: ProximityState, sample: Int?) {
        guard powered else { self = .unavailable; return }
        guard selected else { self = .unconfigured; return }
        guard let sample = sample, sample < 0 else {
            self = state == .away ? .lost : .waiting
            return
        }
        switch state {
        case .near: self = .nearby(sample)
        case .away: self = .away(sample)
        case .unknown: self = .undecided(sample)
        }
    }

    var reading: Int? {
        switch self {
        case .nearby(let value), .away(let value), .undecided(let value): return value
        default: return nil
        }
    }

    // Use the same dBm range as the threshold picker. This is not a distance.
    var fraction: Double {
        guard let reading = reading else { return 0 }
        return Double(min(-30, max(-100, reading)) + 100) / 70
    }
}
