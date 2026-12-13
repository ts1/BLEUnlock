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

// The editor needs a numeric starting pair even when an action is globally off.
// The on/off flags remain global and are never persisted as device thresholds.
extension DeviceThresholds {
    static func editorDefaults(lock: Int?, unlock: Int?) -> DeviceThresholds {
        let low = lock.flatMap { range.contains($0) ? $0 : nil }
        let high = unlock.flatMap { range.contains($0) ? $0 : nil }
        let pair = DeviceThresholds(lock: low ?? min(defaults.lock, high ?? defaults.unlock),
                                    unlock: high ?? max(defaults.unlock, low ?? defaults.lock))
        return pair.isValid ? pair : defaults
    }

    // Keep the menu short while showing exact one-dBm changes from the stepper.
    static func presets(in bounds: ClosedRange<Int>, current: Int) -> [Int] {
        bounds.reversed().filter { $0.isMultiple(of: 5) || $0 == current }
    }
}
