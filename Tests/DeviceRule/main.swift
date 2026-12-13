var checks = 0
func check(_ condition: Bool, _ message: String) {
    guard condition else { fatalError(message) }
    checks += 1
}

check(DeviceThresholds.defaults == DeviceThresholds(lock: -80, unlock: -60), "Shared defaults for editor and monitor")
check(DeviceThresholds.defaults.isValid, "Defaults must be selectable")
check(DeviceThresholds.range == -95 ... -30, "Exclude disabled sentinels from per-device thresholds")
for (lock, unlock) in [(-95, -95), (-95, -30), (-30, -30), (-81, -67), (-72, -71)] {
    check(DeviceThresholds(lock: lock, unlock: unlock).isValid, "Valid integer threshold pair")
}
for (lock, unlock) in [(-96, -80), (-70, -29), (-29, -29), (-96, -96), (-60, -61),
                       (-100, -65), (-70, 1), (Int.min, Int.max)] {
    check(!DeviceThresholds(lock: lock, unlock: unlock).isValid, "Reject reversed or out-of-range thresholds")
}

let watch = DeviceRule.device("w")
let phone = DeviceRule.device("p")
let buds = DeviceRule.device("b")
let both = DeviceRule.all([watch, phone])
let either = DeviceRule.any([watch, phone])
let requiredWatch = DeviceRule.all([watch, .any([phone, buds])])
let optionalWatch = DeviceRule.any([watch, .all([phone, buds])])

// Rows and columns follow this order. A missing reading has the same truth
// table as an explicit unknown, including when another device is decisive.
let states: [ProximityState] = [.away, .unknown, .near]
let andTable: [[ProximityState]] = [
    [.away, .away, .away],
    [.away, .unknown, .unknown],
    [.away, .unknown, .near]
]
let orTable: [[ProximityState]] = [
    [.away, .unknown, .near],
    [.unknown, .unknown, .near],
    [.near, .near, .near]
]
let requiredTable: [[[ProximityState]]] = [
    Array(repeating: [.away, .away, .away], count: 3),
    [[.away, .unknown, .unknown], [.unknown, .unknown, .unknown], [.unknown, .unknown, .unknown]],
    orTable
]
let optionalTable: [[[ProximityState]]] = [
    andTable,
    [[.unknown, .unknown, .unknown], [.unknown, .unknown, .unknown], [.unknown, .unknown, .near]],
    Array(repeating: [.near, .near, .near], count: 3)
]

func verify(_ rule: DeviceRule, _ readings: [String: ProximityState], _ expected: ProximityState) {
    check(rule.evaluate(readings) == expected, "Wrong result for \(rule), \(readings)")
    if readings.values.contains(.unknown) {
        let partial = readings.filter { $0.value != .unknown }
        check(rule.evaluate(partial) == expected, "Missing reading changed \(rule), \(partial)")
    }
}

for (i, w) in states.enumerated() {
    verify(watch, ["w": w, "unrelated": .near], w)
    for (j, p) in states.enumerated() {
        let pair = ["w": w, "p": p]
        verify(both, pair, andTable[i][j])
        verify(either, pair, orTable[i][j])
        for (k, b) in states.enumerated() {
            let triple = ["w": w, "p": p, "b": b]
            verify(requiredWatch, triple, requiredTable[i][j][k])
            verify(optionalWatch, triple, optionalTable[i][j][k])
        }
    }
}

let malformed: [DeviceRule] = [
    .device(""), .all([]), .any([]), .all([watch, watch]),
    .any([watch, .all([phone, watch])]), .all([watch, .any([])]),
    .any([watch, .all([phone, .device("")])])
]
for rule in malformed {
    check(!rule.isValid, "Invalid rule accepted")
    for state in [ProximityState.near, .away] {
        let readings = ["w": state, "p": state, "": state]
        check(rule.evaluate(readings) == .unknown, "Malformed rule reached a decision")
    }
}

func summary(_ rule: DeviceRule) -> String {
    let names = ["w": "Saat", "p": "Telefon", "b": "Kulaklık"]
    return rule.summary(all: "VE", any: "VEYA") { names[$0] ?? "?" }
}

check(requiredWatch.isValid && requiredWatch.identifiers == ["w", "p", "b"], "Stable device order")
check(summary(requiredWatch) == "Saat VE (Telefon VEYA Kulaklık)", "Grouped alternatives")
check(summary(optionalWatch) == "Saat VEYA (Telefon VE Kulaklık)", "Grouped requirements")
let single = DeviceRule.all([.any([watch])])
check(single.isValid && summary(single) == "Saat", "Single device groups flatten")
verify(single, ["w": .near], .near)
check(summary(.any([requiredWatch])) == summary(requiredWatch), "Single root group flattens")
check(summary(.any([.all([both]), buds])) == "(Saat VE Telefon) VEYA Kulaklık", "Retain inner grouping")
let deep = DeviceRule.all([.device("d"), optionalWatch, .device("e")])
check(deep.identifiers == ["d", "w", "p", "b", "e"], "Depth-first identifiers")
check(deep.summary(all: "AND", any: "OR", label: { $0 }) == "d AND (w OR (p AND b)) AND e", "Nested labels")
verify(deep, ["d": .near, "e": .near, "p": .near, "b": .near], .near)
verify(deep, ["d": .near, "w": .near, "e": .away], .away)
verify(deep, ["d": .near, "w": .near], .unknown)

print("DeviceRule: \(checks) checks passed")
