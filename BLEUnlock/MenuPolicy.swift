// The BLE monitor initially assumes presence while it waits for the first sample.
// Never display that assumption or the script's last known RSSI as a live reading.
enum PanelSignal: Equatable {
    case unavailable, unconfigured, waiting, lost
    case nearby(Int), away(Int)

    init(powered: Bool, selected: Bool, present: Bool, sample: Int?) {
        guard powered else { self = .unavailable; return }
        guard selected else { self = .unconfigured; return }
        guard let sample = sample, sample < 0 else {
            self = present ? .waiting : .lost
            return
        }
        self = present ? .nearby(sample) : .away(sample)
    }

    var reading: Int? {
        switch self {
        case .nearby(let value), .away(let value): return value
        default: return nil
        }
    }

    // Use the same dBm range as the threshold picker. This is not a distance.
    var fraction: Double {
        guard let reading = reading else { return 0 }
        return Double(min(-30, max(-100, reading)) + 100) / 70
    }
}
