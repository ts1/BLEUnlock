import Foundation

struct DeviceRuleStore {
    struct Configuration: Codable, Equatable {
        let rule: DeviceRule
        let names: [String: String]
        let thresholds: [String: DeviceThresholds]

        init(rule: DeviceRule, names: [String: String], thresholds: [String: DeviceThresholds] = [:]) {
            self.rule = rule
            self.names = names
            self.thresholds = thresholds
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            rule = try fields.decode(DeviceRule.self, forKey: .rule)
            names = try fields.decode([String: String].self, forKey: .names)
            // Older v1 records omit this key. An explicit null is a damaged record.
            thresholds = fields.contains(.thresholds)
                ? try fields.decode([String: DeviceThresholds].self, forKey: .thresholds)
                : [:]
        }
    }

    private enum StoreError: Error { case invalidRecord }
    private static let key = "deviceRule.v1"
    private static let legacyKey = "device"

    static func load(from prefs: UserDefaults) throws -> Configuration? {
        // A corrupted multi-device rule must never fall back to a weaker single device.
        if let record = prefs.object(forKey: key) {
            guard let data = record as? Data,
                  let config = try? JSONDecoder().decode(Configuration.self, from: data) else {
                throw StoreError.invalidRecord
            }
            return try validated(config)
        }
        guard let legacy = prefs.object(forKey: legacyKey) else { return nil }
        guard let value = legacy as? String, let id = UUID(uuidString: value) else {
            throw StoreError.invalidRecord
        }
        return Configuration(rule: .device(id.uuidString), names: [:])
    }

    static func save(_ config: Configuration, to prefs: UserDefaults) throws {
        let clean = try validated(config)
        let data = try JSONEncoder().encode(clean)
        prefs.set(data, forKey: key)
        let ids = clean.rule.identifiers
        if ids.count == 1 {
            prefs.set(ids[0], forKey: legacyKey)
        } else {
            prefs.removeObject(forKey: legacyKey)
        }
    }

    private static func validated(_ config: Configuration) throws -> Configuration {
        guard config.rule.isValid else { throw StoreError.invalidRecord }
        let ids = Set(config.rule.identifiers)
        guard config.thresholds.allSatisfy({ ids.contains($0.key) && $0.value.isValid }) else {
            throw StoreError.invalidRecord
        }
        var names: [String: String] = [:]
        let separators = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        for id in ids {
            guard UUID(uuidString: id)?.uuidString == id else { throw StoreError.invalidRecord }
            if let value = config.names[id] {
                let name = value.components(separatedBy: separators)
                    .filter { !$0.isEmpty }.joined(separator: " ")
                if !name.isEmpty { names[id] = name }
            }
        }
        return Configuration(rule: config.rule, names: names, thresholds: config.thresholds)
    }
}
