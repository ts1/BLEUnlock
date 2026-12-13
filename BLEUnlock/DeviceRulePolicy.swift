struct DeviceThresholds: Codable, Equatable {
    let lock: Int
    let unlock: Int
    static let range = -95 ... -30
    static let defaults = DeviceThresholds(lock: -80, unlock: -60)

    var isValid: Bool {
        Self.range.contains(lock) && Self.range.contains(unlock) && lock <= unlock
    }
}

enum ProximityState: Equatable {
    case unknown, near, away
}

indirect enum DeviceRule: Equatable, Codable {
    case device(String)
    case all([DeviceRule])
    case any([DeviceRule])

    var identifiers: [String] {
        switch self {
        case .device(let id): return [id]
        case .all(let children), .any(let children): return children.flatMap(\.identifiers)
        }
    }

    var isValid: Bool {
        var seen = Set<String>()
        func validate(_ rule: DeviceRule) -> Bool {
            switch rule {
            case .device(let id):
                return !id.isEmpty && seen.insert(id).inserted
            case .all(let children), .any(let children):
                return !children.isEmpty && children.allSatisfy(validate)
            }
        }
        return validate(self)
    }

    func evaluate(_ states: [String: ProximityState]) -> ProximityState {
        // Even a decisive branch must not hide a malformed sibling.
        guard isValid else { return .unknown }
        func resolve(_ rule: DeviceRule) -> ProximityState {
            switch rule {
            case .device(let id):
                return states[id] ?? .unknown
            case .all(let children):
                let results = children.map(resolve)
                if results.contains(.away) { return .away }
                return results.contains(.unknown) ? .unknown : .near
            case .any(let children):
                let results = children.map(resolve)
                if results.contains(.near) { return .near }
                return results.contains(.unknown) ? .unknown : .away
            }
        }
        return resolve(self)
    }

    func summary(all: String, any: String, label: (String) -> String) -> String {
        func render(_ rule: DeviceRule, nested: Bool) -> String {
            let children: [DeviceRule]
            let op: String
            switch rule {
            case .device(let id): return label(id)
            case .all(let group): (children, op) = (group, all)
            case .any(let group): (children, op) = (group, any)
            }
            if children.isEmpty { return "" }
            if children.count == 1 { return render(children[0], nested: nested) }
            let text = children.map { render($0, nested: true) }.joined(separator: " \(op) ")
            return nested ? "(\(text))" : text
        }
        return render(self, nested: false)
    }
}
