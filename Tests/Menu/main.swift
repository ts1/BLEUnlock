var checks = 0
func check(_ condition: Bool, _ message: String) {
    guard condition else { fatalError(message) }
    checks += 1
}
for present in [false, true] {
    for sample in [nil, 0, 127, -65] as [Int?] {
        let offline = PanelSignal(powered: false, selected: true, state: present ? .near : .away, sample: sample)
        let empty = PanelSignal(powered: true, selected: false, state: present ? .near : .away, sample: sample)
        check(offline == .unavailable && offline.reading == nil, "radio unavailable hides cached RSSI")
        check(empty == .unconfigured && empty.reading == nil, "no selected device")
        let live = PanelSignal(powered: true, selected: true, state: present ? .near : .away, sample: sample)
        if sample == -65 {
            check(live == (present ? .nearby(-65) : .away(-65)), "presence is independent of signal strength")
            check(live.reading == sample && live.fraction == 0.5, "midpoint of dBm scale")
        } else {
            check(live == (present ? .waiting : .lost), "no confirmed sample")
            check(live.reading == nil && live.fraction == 0, "no stale meter")
        }
    }
}
for (sample, expected) in [(-127, 0.0), (-100, 0), (-30, 1), (-1, 1)] {
    let signal = PanelSignal(powered: true, selected: true, state: .near, sample: sample)
    check(signal.fraction == expected && signal.reading == sample, "only the meter is clamped")
}
let undecided = PanelSignal(powered: true, selected: true, state: .unknown, sample: -65)
check(undecided == .undecided(-65) && undecided.reading == -65, "hysteresis is not an arrival")
check(PanelSignal(powered: true, selected: true, state: .unknown, sample: nil) == .waiting, "unknown after wake")
print("Menu: \(checks) checks passed")
