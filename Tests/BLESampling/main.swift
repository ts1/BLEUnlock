import Foundation

// Production BLE.swift runs against a deterministic run loop and inert CoreBluetooth objects.
enum ProcessInfo {
    static let processInfo = RunLoop.main
}
final class Timer {
    let interval: Double
    let repeats: Bool
    let block: (Timer) -> Void
    var deadline: Double
    var valid = true

    init(timeInterval: Double, repeats: Bool, block: @escaping (Timer) -> Void) {
        interval = timeInterval
        deadline = RunLoop.main.systemUptime + timeInterval
        self.repeats = repeats
        self.block = block
    }
    func invalidate() { valid = false }
}
final class RunLoop {
    enum Mode { case common }
    static let main = RunLoop()
    var systemUptime = 0.0
    var timers: [Timer] = []
    var pollingCount: Int { timers.filter { $0.valid && $0.repeats }.count }

    func add(_ timer: Timer, forMode: Mode) { timers.append(timer) }
    func advance(_ seconds: Double) {
        let end = systemUptime + seconds
        while let timer = timers.filter({ $0.valid && $0.deadline <= end }).min(by: { $0.deadline < $1.deadline }) {
            systemUptime = timer.deadline
            timer.block(timer)
            if timer.repeats { timer.deadline += timer.interval } else { timer.invalidate() }
        }
        systemUptime = end
        timers.removeAll { !$0.valid }
    }
}
struct TestLogger {
    func info(_ message: String) {}
    func debug(_ message: String) {}
    func error(_ message: String) {}
}
let bleLogger = TestLogger()
typealias CBUUID = Int
let DeviceInformation = 1, ManufacturerName = 2, ModelName = 3, ExposureNotification = 4
let CBCentralManagerScanOptionAllowDuplicatesKey = "duplicates"
let CBAdvertisementDataServiceUUIDsKey = "services"
let CBAdvertisementDataManufacturerDataKey = "data"
let CBAdvertisementDataLocalNameKey = "localName"
protocol CBCentralManagerDelegate {}
protocol CBPeripheralDelegate {}

final class CBCharacteristic {
    var uuid = 0
    var value: Data?
}
final class CBService {
    var uuid = 0
    var characteristics: [CBCharacteristic]?
}
final class CBPeripheral {
    enum State { case connected, connecting, disconnected }
    let identifier: UUID
    var name: String?
    var rule: DeviceRule { .device(identifier.uuidString) }
    weak var delegate: BLE?
    var state = State.disconnected
    var services: [CBService]?
    var reads = 0
    var discoveries = 0
    var onRead: (() -> Void)?
    init(_ id: UUID = UUID()) { identifier = id }
    func readRSSI() { reads += 1; onRead?() }
    func discoverServices(_ services: [Int]) { discoveries += 1 }
    func discoverCharacteristics(_ ids: [Int], for service: CBService) {}
    func readValue(for characteristic: CBCharacteristic) {}
}
final class CBCentralManager {
    enum State: Int { case poweredOn, poweredOff, resetting }
    var state = State.poweredOn
    var isScanning = false
    var starts = 0
    var stops = 0
    var connections: [UUID] = []
    var cancellations: [UUID] = []
    init(delegate: BLE, queue: DispatchQueue?) {}
    func scanForPeripherals(withServices: [Int]?, options: [String: Bool]) {
        starts += 1
        isScanning = true
    }
    func stopScan() { stops += 1; isScanning = false }
    func connect(_ peripheral: CBPeripheral, options: [String: Any]?) {
        connections.append(peripheral.identifier)
        peripheral.state = .connecting
    }
    func cancelPeripheralConnection(_ peripheral: CBPeripheral) {
        cancellations.append(peripheral.identifier)
        peripheral.state = .disconnected
    }
}
final class Device {
    let uuid: UUID
    var peripheral: CBPeripheral?
    var scanTimer: Timer?
    var manufacture: String?
    var model: String?
    var blName: String?
    var advData: Data?
    var rssi = 0
    init(uuid: UUID) { self.uuid = uuid }
}

final class Fixture: BLEDelegate {
    let ble = BLE()
    var manager: CBCentralManager { ble.centralMgr }
    var events: [String] = []
    var uncertain = 0
    var warnings = 0
    var readingsAtTransition: [[Int?]] = []
    var picker: [UUID] = []
    var clock: RunLoop { .main }

    init(_ rule: DeviceRule?, passive: Bool = false, thresholds: [String: DeviceThresholds] = [:]) {
        clock.systemUptime = 0
        clock.timers.removeAll()
        ble.delegate = self
        ble.setPassiveMode(passive)
        ble.startMonitoring(rule, thresholds: thresholds)
    }

    func readingsChanged() {}
    func presenceUncertain() { uncertain += 1 }
    func updatePresence(presence: Bool, reason: String) {
        check(presence == ble.presence, "updated aggregate is visible before event")
        events.append(reason)
        readingsAtTransition.append((ble.rule?.identifiers ?? []).compactMap(UUID.init(uuidString:)).map(ble.reading))
    }
    func bluetoothStateChanged() {}
    func bluetoothPowerWarn() { warnings += 1 }
    func newDevice(device: Device) { picker.append(device.uuid) }
    func removeDevice(device: Device) { picker.removeAll { $0 == device.uuid } }
    func updateDevice(device: Device) {}

    func advertise(_ peripheral: CBPeripheral, _ rssi: Int) {
        ble.centralManager(manager, didDiscover: peripheral, advertisementData: [:], rssi: NSNumber(value: rssi))
    }
    func connected(_ peripheral: CBPeripheral) {
        peripheral.state = .connected
        ble.centralManager(manager, didConnect: peripheral)
    }
    func sample(_ peripheral: CBPeripheral, _ rssi: Int, error: Error? = nil) {
        ble.peripheral(peripheral, didReadRSSI: NSNumber(value: rssi), error: error)
    }
    func power(_ state: CBCentralManager.State) {
        manager.state = state
        if state != .poweredOn { manager.isScanning = false }
        ble.centralManagerDidUpdateState(manager)
    }
}

var checks = 0
func check(_ condition: Bool, _ message: String) {
    guard condition else { fatalError(message) }
    checks += 1
}

do {
    let watch = CBPeripheral(), phone = CBPeripheral(), headphones = CBPeripheral()
    let f = Fixture(.all([watch.rule, .any([phone.rule, headphones.rule])]), passive: true)
    let ble = f.ble
    check(ble.state == .unknown && !ble.presence, "no speculative proximity at launch")
    f.advertise(watch, -49)
    check(ble.state == .unknown && f.events.isEmpty, "a missing required group cannot unlock")
    f.advertise(phone, -45)
    check(f.events == ["close"] && f.readingsAtTransition[0] == [-49, -45, nil], "updated readings at arrival")
    f.advertise(headphones, -58)
    for _ in 0..<5 { f.advertise(phone, -91) }
    f.clock.advance(5)
    check(ble.state(for: phone.identifier) == .away && ble.presence, "one alternative still satisfies OR")
    check(ble.reading(for: watch.identifier) == -49 && f.events.count == 1, "independent sample windows")
    for _ in 0..<5 { f.advertise(headphones, -91) }
    f.clock.advance(5)
    check(f.events == ["close", "away"], "only the last alternative triggers departure")
    f.advertise(headphones, -60)
    check(f.events == ["close", "away", "close"], "a returning alternative restores the rule")
    for _ in 0..<5 { f.advertise(watch, -93) }
    f.clock.advance(5)
    check(!ble.presence && f.events.last == "away", "required device overrides a close alternative")
    check(f.manager.connections.isEmpty && f.clock.pollingCount == 0, "passive mode never connects")
}

do {
    let a = CBPeripheral(), b = CBPeripheral()
    let f = Fixture(.any([a.rule, b.rule]), passive: true)
    f.advertise(a, -40)
    let uncertain = f.uncertain
    for _ in 0..<5 { f.advertise(a, -90) }
    f.clock.advance(5)
    check(f.ble.state == .unknown && !f.ble.presence && f.uncertain == uncertain + 1, "uncertainty revokes pending unlock")
    check(f.events == ["close"], "unknown alone cannot trigger an automatic lock")
    f.clock.advance(55)
    check(f.events == ["close", "lost"], "unseen alternative times out once")
    check(f.ble.reading(for: a.identifier) == nil, "lost sample clears meter")
}

do {
    let a = CBPeripheral(), b = CBPeripheral()
    let f = Fixture(.all([a.rule, b.rule]), passive: true)
    f.advertise(a, -95)
    f.clock.advance(5)
    check(f.events == ["away"], "an initial weak measurement starts the normal lock delay")
    f.advertise(a, -50)
    check(f.ble.state == .unknown, "recovery with an unseen requirement is uncertain")
    f.clock.advance(55)
    check(f.events == ["away"], "away to unknown to away cannot repeat a lock")
    f.advertise(b, -40)
    check(f.ble.presence, "both requirements are now fresh")
    f.clock.advance(5)
    check(f.events == ["away", "close", "lost"] && f.ble.reading(for: b.identifier) == -40,
          "one timeout does not erase the other device's reading")
}

do {
    let a = CBPeripheral()
    let f = Fixture(a.rule, passive: true)
    f.advertise(a, -65)
    f.clock.advance(10)
    check(f.events.isEmpty && f.ble.state == .unknown, "first reading in hysteresis band grants neither action")
    f.advertise(a, -60)
    for _ in 0..<5 { f.advertise(a, -91) }
    f.clock.advance(4)
    f.advertise(a, -30)
    f.clock.advance(1)
    check(f.ble.presence && f.events == ["close"], "average recovered before the lock delay")
    for _ in 0..<5 { f.advertise(a, -91) }
    f.clock.advance(5)
    f.advertise(a, -65)
    check(f.ble.state == .away, "hysteresis cannot reopen after departure")
    f.clock.advance(60)
    check(f.events == ["close", "away"], "signal loss after a departure has no duplicate side effect")
    f.advertise(a, -59)
    check(f.ble.reading(for: a.identifier) == -59 && f.ble.presence, "new strong sample starts a fresh window")
}

do {
    let a = CBPeripheral()
    let f = Fixture(a.rule)
    for rssi in [0, 1, 127] { f.advertise(a, rssi) }
    check(f.manager.connections.isEmpty && f.ble.reading(for: a.identifier) == nil, "invalid discoveries are ignored")
    f.clock.advance(60)
    check(f.events == ["lost"], "a completely unseen rule still times out")
    f.advertise(a, -65)
    a.onRead = { [weak f, weak a] in
        guard let f = f, let a = a else { return }
        check(f.ble.isActive(for: a.identifier), "polling exists before the initial read callback")
        f.sample(a, 127)
    }
    f.connected(a)
    check(a.delegate === f.ble && a.reads == 1 && f.clock.pollingCount == 1, "one immediate active read")
    f.clock.advance(2)
    check(a.reads == 2 && !f.manager.isScanning, "rejected first sample gets a two-second retry")
    f.clock.advance(8)
    check(a.reads == 6 && f.ble.isActive(for: a.identifier), "polling includes the ten-second boundary")
    f.clock.advance(2)
    check(f.manager.cancellations == [a.identifier] && f.manager.isScanning && f.clock.pollingCount == 0,
          "continuous rejections resume scanning")
    f.sample(a, -35)
    check(!f.ble.presence && f.ble.reading(for: a.identifier) == -65, "a late read cannot reestablish polling")
}

do {
    let a = CBPeripheral(), b = CBPeripheral()
    let f = Fixture(.all([a.rule, b.rule]))
    a.name = "  First  "
    f.advertise(a, -65)
    f.connected(a)
    check(f.manager.isScanning && f.ble.name(for: a.identifier) == "First", "keep scanning for missing peer")
    f.advertise(b, -68)
    f.connected(b)
    f.connected(b)
    check(!f.manager.isScanning && f.clock.pollingCount == 2 && b.reads == 1, "one polling timer per connected device")
    for (rssi, error) in [(0, nil), (1, nil), (127, nil), (-30, NSError(domain: "test", code: 1))] {
        f.sample(a, rssi, error: error)
        check(f.ble.reading(for: a.identifier) == -65, "invalid reads do not refresh the sample")
    }
    f.clock.advance(9)
    f.sample(b, -49)
    f.clock.advance(3)
    check(f.manager.cancellations == [a.identifier] && f.manager.isScanning, "timeout disconnects only one device")
    check(f.ble.isActive(for: b.identifier) && f.ble.reading(for: b.identifier) == -49,
          "a valid read extends only its own polling deadline")
    f.clock.advance(8)
    check(f.clock.pollingCount == 0 && f.manager.cancellations == [a.identifier, b.identifier],
          "the second polling deadline expires independently")
}

do {
    let a = CBPeripheral(), b = CBPeripheral()
    let f = Fixture(nil)
    f.ble.startScanning()
    f.advertise(a, -40)
    f.connected(a)
    f.advertise(b, -40)
    f.ble.stopScanning()
    f.ble.startMonitoring(.all([a.rule, b.rule]))
    check(f.ble.state == .unknown && f.ble.reading(for: a.identifier) == nil,
          "picker measurements never authorize the new rule")
    check(a.reads == 1 && f.ble.isActive(for: a.identifier), "new selection can reuse a picker connection")
    f.connected(b)
    check(f.manager.connections.count == 2 && b.reads == 1, "adopt an in-flight connection without a second request")
    f.sample(a, -40)
    f.sample(b, -50)
    check(f.events == ["close"], "only fresh samples from both selected peripherals authorize arrival")
}

do {
    let a = CBPeripheral(), other = CBPeripheral()
    let f = Fixture(a.rule)
    f.ble.startScanning()
    f.advertise(a, -50)
    f.connected(a)
    f.advertise(other, -45)
    f.connected(other)
    f.sample(other, -80)
    check(f.picker.count == 2 && f.manager.isScanning, "explicit scan survives an active connection")
    check(other.discoveries == 1 && other.reads == 0, "picker-only discovery cannot enter polling")
    check(f.manager.connections == [a.identifier, other.identifier], "no duplicate connects for monitored picker entries")
    f.ble.stopScanning()
    check(!f.manager.isScanning, "closing picker stops scan when every monitor is active")
    a.onRead = { [weak f, weak a] in
        if let a = a { f?.sample(a, -50) }
    }
    f.clock.advance(60)
    check(f.picker.isEmpty && f.manager.cancellations == [other.identifier],
          "picker expiry cannot cancel an active monitor")
    check(f.ble.presence && f.ble.isActive(for: a.identifier), "active polling outlives picker entries")
    a.state = .disconnected
    f.clock.advance(2)
    check(f.manager.isScanning && f.manager.connections.last == a.identifier, "a disconnected poll retries and scans")
    a.state = .disconnected
    f.ble.centralManager(f.manager, didFailToConnect: a, error: nil)
    f.advertise(a, -52)
    f.connected(a)
    a.state = .disconnected
    f.ble.centralManager(f.manager, didDisconnectPeripheral: a, error: nil)
    check(!f.ble.isActive(for: a.identifier) && f.manager.isScanning, "disconnect exits active mode immediately")
}

do {
    let a = CBPeripheral(), b = CBPeripheral()
    let f = Fixture(a.rule)
    f.advertise(a, -50)
    f.connected(a)
    f.ble.startMonitoring(b.rule)
    f.sample(a, -40)
    f.connected(a)
    check(f.ble.state == .unknown && f.ble.reading(for: a.identifier) == nil, "removed device cannot influence new rule")
    check(f.clock.pollingCount == 0 && f.manager.isScanning, "removed polling has no outstanding timer")
    f.advertise(b, -65)
    check(f.ble.reading(for: b.identifier) == -65, "previous device cannot contaminate a new average")
    f.clock.advance(60)
    check(f.events == ["close", "lost"] && f.manager.cancellations.last == b.identifier, "connection and signal deadlines expire")
    f.ble.startMonitoring(nil)
    check(!f.manager.isScanning && f.ble.rule == nil && !f.ble.presence, "empty configuration stops monitoring")
    f.ble.startMonitoring(.any([a.rule, .device("malformed")]))
    f.advertise(a, -28)
    check(!f.ble.presence && f.ble.rule == nil, "invalid identifiers cannot weaken an OR rule")
}

do {
    let a = CBPeripheral()
    let f = Fixture(a.rule)
    f.advertise(a, -40)
    f.connected(a)
    f.ble.suspendMonitoring()
    f.sample(a, -43)
    f.clock.advance(120)
    check(f.ble.state == .unknown && f.events == ["close"], "sleep discards samples and deadlines")
    check(!f.manager.isScanning && f.clock.pollingCount == 0, "sleep suspends scanning and polling")
    f.ble.resumeMonitoring()
    f.sample(a, -43)
    check(f.manager.isScanning && !f.ble.presence && f.ble.reading(for: a.identifier) == nil,
          "wake cannot reuse a pre-sleep connection or its readings")
    let fresh = CBPeripheral(a.identifier)
    f.advertise(fresh, -65)
    f.connected(fresh)
    a.state = .connected
    f.sample(a, -30)
    check(!f.ble.presence && f.ble.reading(for: a.identifier) == -65, "obsolete peripheral instance cannot unlock")
    f.sample(fresh, -50)
    f.ble.setPassiveMode(true)
    check(f.manager.isScanning && f.clock.pollingCount == 0, "passive mode cancels active polling")
    f.sample(fresh, -90)
    check(f.ble.reading(for: a.identifier) == -50, "passive mode ignores late reads")
    f.ble.setPassiveMode(false)
    f.advertise(fresh, -50)
    check(fresh.state == .connecting, "active mode reconnects after passive scanning")
    f.power(.poweredOff)
    check(!f.ble.presence && f.ble.reading(for: a.identifier) == nil, "Bluetooth loss clears positive readings")
    f.power(.resetting)
    f.power(.poweredOn)
    check(f.manager.isScanning && f.ble.state == .unknown, "Bluetooth recovery requires a fresh sample")
    f.clock.advance(60)
    check(f.events.last == "lost", "Bluetooth loss cannot bypass the signal deadline")
}

do {
    let a = CBPeripheral(), b = CBPeripheral()
    let f = Fixture(.all([a.rule, b.rule]))
    f.ble.unlockRSSI = f.ble.UNLOCK_DISABLED
    f.advertise(a, -70)
    f.connected(a)
    f.advertise(b, -85)
    f.connected(b)
    check(f.ble.state(for: a.identifier) == .near, "lock-only mode uses the lock threshold")
    let prior = f.uncertain
    f.ble.unlockRSSI = -60
    check(f.uncertain == prior + 1 && f.ble.state == .unknown, "changing unlock threshold cancels pending authorization")
    check(f.ble.reading(for: a.identifier) == nil && f.ble.reading(for: b.identifier) == nil,
          "every device must satisfy the new threshold independently")
    check(f.clock.pollingCount == 2 && a.reads == 2 && b.reads == 2 && f.manager.cancellations.isEmpty,
          "threshold edits request fresh samples without replacing connections or polling timers")
    f.sample(a, -70)
    f.sample(b, -50)
    check(f.ble.state == .unknown && f.events.isEmpty, "old lock-only presence cannot satisfy the new unlock rule")
    f.sample(a, -60)
    check(f.ble.presence && f.events == ["close"], "the updated rule accepts fresh readings")
    f.ble.lockRSSI = -80
    f.ble.unlockRSSI = -60
    f.ble.proximityTimeout = 5
    f.ble.signalTimeout = 60
    check(f.ble.presence && f.uncertain == prior + 1 && a.reads == 2 && b.reads == 2,
          "reapplying unchanged settings preserves proximity and polling")
}

do {
    let a = CBPeripheral()
    let f = Fixture(a.rule, passive: true)
    f.advertise(a, -90)
    f.clock.advance(4)
    f.ble.lockRSSI = -95
    f.advertise(a, -90)
    f.clock.advance(1)
    check(f.events.isEmpty && f.ble.state == .unknown, "old weak-signal deadline cannot lock after threshold change")
    f.advertise(a, -105)
    f.clock.advance(4)
    f.ble.proximityTimeout = 15
    f.advertise(a, -98)
    f.clock.advance(14)
    check(f.events.isEmpty, "changed lock delay replaces an outstanding departure timer")
    f.clock.advance(1)
    check(f.events == ["away"], "new lock delay applies to the first fresh weak reading")
    f.ble.lockRSSI = -80
    f.advertise(a, -90)
    f.clock.advance(15)
    check(f.ble.state == .away && f.events == ["away"], "an edit while away does not duplicate the lock")
}

do {
    let a = CBPeripheral()
    let f = Fixture(a.rule, passive: true)
    f.ble.signalTimeout = 600
    f.advertise(a, -50)
    f.clock.advance(61)
    check(f.ble.presence, "extending the timeout replaces the previous deadline")
    f.ble.signalTimeout = 30
    check(!f.ble.presence && f.ble.reading(for: a.identifier) == nil && f.manager.isScanning,
          "shortening timeout revokes old readings without interrupting passive scanning")
    f.clock.advance(29)
    f.ble.signalTimeout = 30
    check(f.events == ["close"], "new timeout allows time for a fresh measurement")
    f.clock.advance(1)
    check(f.events == ["close", "lost"], "a silent device uses the new timeout even if unchanged preferences are reapplied")
    f.clock.advance(600)
    check(f.events == ["close", "lost"], "the superseded timeout cannot repeat a departure")
}

do {
    let f = Fixture(nil)
    let item = CBPeripheral()
    f.ble.startScanning()
    f.ble.centralManager(f.manager, didDiscover: item, advertisementData: [CBAdvertisementDataLocalNameKey: "Headphones"], rssi: -45)
    check(f.ble.name(for: item.identifier) == "Headphones", "picker can use the advertised local name")
}

do {
    let watch = CBPeripheral(), phone = CBPeripheral(), headphones = CBPeripheral()
    let rule = DeviceRule.all([watch.rule, .any([phone.rule, headphones.rule])])
    let settings = [
        watch.identifier.uuidString: DeviceThresholds(lock: -85, unlock: -70),
        phone.identifier.uuidString: DeviceThresholds(lock: -60, unlock: -45),
    ]
    let f = Fixture(rule, passive: true, thresholds: settings)
    for device in [watch, phone, headphones] { f.advertise(device, -65) }
    f.clock.advance(5)
    check(f.ble.state(for: watch.identifier) == .near && f.ble.state(for: phone.identifier) == .away,
          "the same signal can mean near for the watch and away for the phone")
    check(f.ble.state(for: headphones.identifier) == .unknown && f.events.isEmpty,
          "headphones inherit the global hysteresis band")
    f.advertise(phone, -45)
    check(f.events == ["close"], "a custom unlock threshold is inclusive")
    f.advertise(headphones, -60)
    for _ in 0..<5 { f.advertise(phone, -65) }
    f.clock.advance(5)
    check(f.ble.state(for: phone.identifier) == .away && f.events == ["close"],
          "an inherited alternative keeps the nested rule satisfied")
    for _ in 0..<5 { f.advertise(watch, -85) }
    f.clock.advance(5)
    check(f.ble.presence, "a custom lock threshold is not crossed at equality")
    for _ in 0..<5 { f.advertise(watch, -86) }
    f.clock.advance(5)
    check(f.events == ["close", "away"], "the required custom device controls departure")
}

do {
    let a = CBPeripheral(), b = CBPeripheral()
    let rule = DeviceRule.all([a.rule, b.rule])
    let f = Fixture(rule)
    for device in [a, b] {
        f.advertise(device, -55)
        f.connected(device)
    }
    let settings = [a.identifier.uuidString: DeviceThresholds(lock: -70, unlock: -40)]
    let prior = f.uncertain
    f.ble.startMonitoring(rule, thresholds: settings)
    check(f.ble.state == .unknown && f.uncertain == prior + 1, "an edited requirement revokes stale authorization")
    check(f.ble.reading(for: a.identifier) == nil && f.ble.reading(for: b.identifier) == -55,
          "only the edited device loses its old average")
    check(a.reads == 2 && b.reads == 1 && f.clock.pollingCount == 2 && f.manager.cancellations.isEmpty,
          "only the edited device is sampled immediately and both connections survive")
    f.sample(a, -55)
    check(!f.ble.presence && f.events == ["close"], "the former global threshold cannot authorize an edited device")
    f.sample(a, -40)
    check(f.ble.presence && f.events == ["close", "close"], "new evidence can restore a revoked authorization")
    f.ble.startMonitoring(rule, thresholds: settings)
    check(f.ble.presence && f.uncertain == prior + 1 && a.reads == 2 && b.reads == 1,
          "saving identical thresholds preserves the existing decision")
    f.ble.startMonitoring(rule)
    check(f.ble.thresholds.isEmpty && !f.ble.presence && a.reads == 3 && b.reads == 1,
          "removing a custom threshold requires one new reading")
    f.sample(a, -55)
    check(f.ble.presence, "removal restores global thresholds")
}

do {
    let a = CBPeripheral(), b = CBPeripheral()
    let rule = DeviceRule.any([a.rule, b.rule])
    let f = Fixture(rule, passive: true)
    f.advertise(a, -40)
    f.advertise(b, -40)
    let prior = f.uncertain
    f.clock.advance(45)
    f.ble.startMonitoring(rule, thresholds: [a.identifier.uuidString: DeviceThresholds(lock: -65, unlock: -35)])
    check(f.ble.presence && f.uncertain == prior && f.events == ["close"],
          "an unchanged OR alternative does not revoke or repeat the arrival")
    f.advertise(a, -55)
    f.clock.advance(15)
    check(f.ble.state(for: b.identifier) == .away && f.ble.state == .unknown,
          "editing a different device cannot extend a silent peer's signal deadline")
    f.clock.advance(45)
    check(f.events == ["close", "lost"], "each device keeps its own expiry after a partial edit")
}

do {
    let a = CBPeripheral(), b = CBPeripheral()
    let rule = DeviceRule.all([a.rule, b.rule])
    let f = Fixture(rule, passive: true)
    f.advertise(a, -55)
    f.advertise(b, -90)
    f.clock.advance(4)
    f.ble.startMonitoring(rule, thresholds: [a.identifier.uuidString: DeviceThresholds(lock: -90, unlock: -70)])
    f.clock.advance(1)
    check(f.ble.state(for: b.identifier) == .away && f.events == ["away"],
          "a peer's pending lock delay also survives a threshold edit")
    f.ble.startMonitoring(rule, thresholds: [b.identifier.uuidString: DeviceThresholds(lock: -75, unlock: -50)])
    f.advertise(b, -90)
    f.clock.advance(5)
    check(f.ble.state == .away && f.events == ["away"], "edits while away do not replay a departure")
}

do {
    let a = CBPeripheral(), b = CBPeripheral()
    let rule = DeviceRule.any([a.rule, b.rule])
    let settings = [a.identifier.uuidString: DeviceThresholds(lock: -85, unlock: -70)]
    let f = Fixture(rule, thresholds: settings)
    f.advertise(a, -65)
    f.connected(a)
    f.advertise(b, -55)
    f.connected(b)
    f.ble.unlockRSSI = -50
    check(f.ble.reading(for: a.identifier) == -65 && f.ble.reading(for: b.identifier) == nil,
          "a numeric global unlock edit only invalidates inherited readings")
    f.sample(b, -50)
    f.ble.lockRSSI = -75
    check(a.reads == 1 && b.reads == 3 && f.ble.presence && f.events == ["close"],
          "numeric global edits leave custom devices and their active OR decision untouched")
    f.ble.unlockRSSI = f.ble.UNLOCK_DISABLED
    check(a.reads == 2 && b.reads == 4 && f.ble.state == .unknown,
          "a global enablement change invalidates every affected device")
    f.sample(a, -85)
    check(f.ble.presence, "lock-only mode uses the custom lock value for arrival")
    f.ble.lockRSSI = f.ble.LOCK_DISABLED
    let prior = f.events
    f.sample(a, -35)
    check(f.ble.state == .unknown && f.ble.reading(for: a.identifier) == -35,
          "custom settings cannot activate either disabled action")
    f.clock.advance(60)
    check(f.events == prior && f.ble.state == .unknown, "fully disabled actions ignore departures and signal loss")
    f.ble.unlockRSSI = -50
    f.advertise(a, -70)
    check(f.ble.presence, "unlock-only mode uses the device's custom unlock value")
    for _ in 0..<5 { f.advertise(a, -75) }
    f.clock.advance(5)
    check(f.ble.state(for: a.identifier) == .away, "unlock-only mode uses its threshold in both directions")
    f.ble.lockRSSI = -80
    check(f.ble.state(for: a.identifier) == .unknown && f.ble.reading(for: a.identifier) == nil,
          "resuming normal mode after a disabled action requires a fresh sample")
}

do {
    let a = CBPeripheral()
    let settings = [a.identifier.uuidString: DeviceThresholds(lock: -70, unlock: -40)]
    let f = Fixture(a.rule, passive: true, thresholds: settings)
    f.advertise(a, -39)
    f.ble.suspendMonitoring()
    f.ble.resumeMonitoring()
    f.advertise(a, -55)
    check(f.ble.thresholds == settings && !f.ble.presence, "wake preserves custom thresholds, not authorization")
    f.advertise(a, -39)
    check(f.ble.presence, "a fresh post-wake reading reaches the custom threshold")
    f.ble.startMonitoring(nil)
    check(f.ble.thresholds.isEmpty && !f.ble.presence, "stopping monitoring removes overrides")
}

do {
    let a = CBPeripheral(), b = CBPeripheral()
    let rule = DeviceRule.any([a.rule, b.rule])
    for settings in [
        [b.identifier.uuidString: DeviceThresholds(lock: -40, unlock: -60)],
        [b.identifier.uuidString: DeviceThresholds(lock: -100, unlock: -60)],
        [b.identifier.uuidString: DeviceThresholds(lock: -70, unlock: 1)],
        [UUID().uuidString: DeviceThresholds.defaults],
    ] {
        let f = Fixture(rule, passive: true)
        f.advertise(a, -45)
        f.ble.startMonitoring(rule, thresholds: settings)
        f.advertise(a, -40)
        check(f.ble.rule == nil && f.ble.thresholds.isEmpty && !f.ble.presence && f.events == ["close"],
              "malformed overrides anywhere in the configuration revoke the entire OR rule")
    }
}

print("BLESampling: \(checks) checks passed (production monitor, simulated radio and clock)")
