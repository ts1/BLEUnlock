import Foundation

typealias Store = DeviceRuleStore
typealias Configuration = DeviceRuleStore.Configuration

var checks = 0
func check(_ condition: Bool, _ message: String) {
    guard condition else { fatalError(message) }
    checks += 1
}

func expectFailure(_ body: () throws -> Void, _ message: String) {
    do {
        try body()
        fatalError(message)
    } catch {
        checks += 1
    }
}

func testStore() throws {
    let suite = "BLEUnlock.DeviceRuleStore.Tests." + UUID().uuidString
    guard let prefs = UserDefaults(suiteName: suite) else { fatalError("Cannot create test suite") }
    defer { prefs.removePersistentDomain(forName: suite) }

    let key = "deviceRule.v1"
    let watch = "AAAA0001-0000-4000-8000-000000000001"
    let phone = "BBBB0002-0000-4000-8000-000000000002"
    let buds = "CCCC0003-0000-4000-8000-000000000003"
    let other = "DDDD0004-0000-4000-8000-000000000004"
    let single = Configuration(rule: .device(watch), names: [:])
    let rule = DeviceRule.all([.device(watch), .any([.device(phone), .device(buds)])])
    let clean = Configuration(rule: rule, names: [watch: "Saat", phone: "New Phone"])
    let dirty = Configuration(rule: rule, names: [
        watch: "  Saat\t", phone: "New\n\u{0} Phone ", buds: " \t\n", other: "Unused"
    ])

    check(try Store.load(from: prefs) == nil, "Fresh suite")
    for invalid in ["", "broken", 42] as [Any] {
        prefs.set(invalid, forKey: "device")
        expectFailure({ _ = try Store.load(from: prefs) }, "Malformed legacy record")
    }
    prefs.set(watch.lowercased(), forKey: "device")
    check(try Store.load(from: prefs) == single, "Canonicalize valid legacy device")
    check(prefs.object(forKey: key) == nil, "Read without migration writes")
    check(prefs.string(forKey: "device") == watch.lowercased(), "Preserve original legacy value")

    try Store.save(dirty, to: prefs)
    check(prefs.object(forKey: "device") == nil, "Do not leave one device from a group")
    guard let data = prefs.data(forKey: key) else { fatalError("Missing versioned Data record") }
    check(try JSONDecoder().decode(Configuration.self, from: data) == clean, "Clean labels on disk")
    check(try Store.load(from: prefs) == clean, "Nested rule round trip")
    prefs.set(other, forKey: "device")
    prefs.set(try JSONEncoder().encode(dirty), forKey: key)
    check(try Store.load(from: prefs) == clean, "Prefer versioned data and sanitize labels on read")

    for bad in [Data(), Data("{}".utf8), Data("invalid".utf8), "not data", 42] as [Any] {
        prefs.set(bad, forKey: key)
        expectFailure({ _ = try Store.load(from: prefs) }, "Bad record fell back to legacy device")
    }

    let invalidRules: [DeviceRule] = [
        .device(""), .device("invalid"), .device(watch.lowercased()),
        .all([]), .any([]), .any([.device(watch), .all([])]),
        .all([.device(watch), .any([.device(watch), .device(phone)])]),
        .any([.device(watch), .device(watch.lowercased())])
    ]
    for invalid in invalidRules {
        let config = Configuration(rule: invalid, names: [:])
        prefs.set(try JSONEncoder().encode(config), forKey: key)
        expectFailure({ _ = try Store.load(from: prefs) }, "Invalid rule accepted on read")
        prefs.set(data, forKey: key)
        expectFailure({ try Store.save(config, to: prefs) }, "Invalid rule saved")
        check(prefs.data(forKey: key) == data, "Failed save overwrote rule")
        check(prefs.string(forKey: "device") == other, "Failed save overwrote legacy key")
    }

    try Store.save(single, to: prefs)
    check(prefs.string(forKey: "device") == watch, "Update legacy key")
    check(try Store.load(from: prefs) == single, "Drop previous names")
    let grouped = Configuration(rule: .any([.all([.device(phone)])]), names: [phone: "Phone"])
    try Store.save(grouped, to: prefs)
    check(prefs.string(forKey: "device") == phone, "Singleton group has one legacy device")
    check(try Store.load(from: prefs) == grouped, "Preserve singleton group on disk")
}

try testStore()
print("DeviceRuleStore: \(checks) checks passed")
