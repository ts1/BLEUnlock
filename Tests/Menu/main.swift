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
let standard = DeviceThresholds.defaults
check(DeviceThresholds.editorDefaults(lock: nil, unlock: nil) == standard, "both actions disabled")
check(DeviceThresholds.editorDefaults(lock: -76, unlock: -54) == DeviceThresholds(lock: -76, unlock: -54),
      "start with existing thresholds")
check(DeviceThresholds.editorDefaults(lock: nil, unlock: -92) == DeviceThresholds(lock: -92, unlock: -92),
      "stronger default lock cannot override a weak unlock setting")
check(DeviceThresholds.editorDefaults(lock: -38, unlock: nil) == DeviceThresholds(lock: -38, unlock: -38),
      "weaker default unlock cannot override a strong lock setting")
for value in DeviceThresholds.range {
    let left = DeviceThresholds.presets(in: DeviceThresholds.range.lowerBound...value, current: value)
    let right = DeviceThresholds.presets(in: value...DeviceThresholds.range.upperBound, current: value)
    check(left.first == value && left.allSatisfy { $0 <= value }, "lock choices and exact value")
    check(right.last == value && right.allSatisfy { $0 >= value }, "unlock choices and exact value")
    check(Set(left).count == left.count && Set(right).count == right.count, "no duplicate preset")
}
print("Menu: \(checks) checks passed")
