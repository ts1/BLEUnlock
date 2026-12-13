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

// The original deviceRule.v1 payload predates per-device signal settings.
struct OriginalConfiguration: Codable, Equatable {
    let rule: DeviceRule
    let names: [String: String]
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

    let original = OriginalConfiguration(rule: rule, names: clean.names)
    let oldData = try JSONEncoder().encode(original)
    prefs.set(oldData, forKey: key)
    check(try Store.load(from: prefs) == clean, "Old v1 payload has no overrides")
    check(prefs.data(forKey: key) == oldData, "Loading the previous format is read-only")

    let watchPair = DeviceThresholds(lock: -81, unlock: -67)
    let phonePair = DeviceThresholds(lock: -95, unlock: -30)
    let tuned = Configuration(rule: rule, names: clean.names, thresholds: [watch: watchPair, phone: phonePair])
    try Store.save(tuned, to: prefs)
    guard let tunedData = prefs.data(forKey: key), let loaded = try Store.load(from: prefs) else {
        fatalError("Missing threshold configuration")
    }
    check(loaded == tuned, "Round-trip independent overrides in a nested rule")
    check(loaded.thresholds[buds] == nil, "A device may inherit the global values")
    check(try JSONDecoder().decode(OriginalConfiguration.self, from: tunedData) == original,
          "The original reader can still decode the rule and names")

    let invalidThresholds: [[String: DeviceThresholds]] = [
        [other: phonePair], [watch.lowercased(): watchPair], ["invalid": watchPair],
        [watch: watchPair, other: phonePair],
        [watch: DeviceThresholds(lock: -55, unlock: -70)],
        [watch: DeviceThresholds(lock: -96, unlock: -50)],
        [phone: DeviceThresholds(lock: -80, unlock: -29)],
        [buds: DeviceThresholds(lock: -100, unlock: 1)]
    ]
    for values in invalidThresholds {
        let invalid = Configuration(rule: rule, names: clean.names, thresholds: values)
        expectFailure({ try Store.save(invalid, to: prefs) }, "Invalid device thresholds saved")
        check(prefs.data(forKey: key) == tunedData, "Invalid edits preserve previous overrides")
        prefs.set(try JSONEncoder().encode(invalid), forKey: key)
        expectFailure({ _ = try Store.load(from: prefs) }, "Invalid thresholds accepted from disk")
        prefs.set(tunedData, forKey: key)
    }

    guard var payload = try JSONSerialization.jsonObject(with: oldData) as? [String: Any] else {
        fatalError("Expected original configuration dictionary")
    }
    prefs.set(watch, forKey: "device")
    let malformed: [Any] = [
        NSNull(), [], "bad", [watch: NSNull()], [watch: ["lock": -70]],
        [watch: ["unlock": -50]], [watch: ["lock": -81.5, "unlock": -67]],
        [watch: ["lock": -81, "unlock": "-67"]], [watch: ["lock": -81, "unlock": NSNull()]]
    ]
    for value in malformed {
        payload["thresholds"] = value
        let badData = try JSONSerialization.data(withJSONObject: payload)
        prefs.set(badData, forKey: key)
        expectFailure({ _ = try Store.load(from: prefs) }, "Corrupted overrides fell back to legacy settings")
        check(prefs.data(forKey: key) == badData, "Reading a damaged record does not rewrite it")
    }

    let resetWatch = Configuration(rule: rule, names: clean.names, thresholds: [phone: phonePair])
    try Store.save(resetWatch, to: prefs)
    check(try Store.load(from: prefs) == resetWatch, "Reset one device without touching the others")
    try Store.save(tuned, to: prefs)
    check(try Store.load(from: prefs) == tuned, "Restore previously saved overrides")
    try Store.save(clean, to: prefs)
    check(try Store.load(from: prefs) == clean, "Reset all devices to inherited settings")
    let tunedSingle = Configuration(rule: .device(watch), names: [:], thresholds: [watch: watchPair])
    try Store.save(tunedSingle, to: prefs)
    check(try Store.load(from: prefs) == tunedSingle && prefs.string(forKey: "device") == watch,
          "Single-device overrides preserve the legacy identifier")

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
