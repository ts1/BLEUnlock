import Foundation
import CoreBluetooth

let DeviceInformation = CBUUID(string:"180A")
let ManufacturerName = CBUUID(string:"2A29")
let ModelName = CBUUID(string:"2A24")
let ExposureNotification = CBUUID(string:"FD6F")

func getMACFromUUID(_ uuid: String) -> String? {
    guard let plist = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.Bluetooth.plist") else { return nil }
    guard let cbcache = plist["CoreBluetoothCache"] as? NSDictionary else { return nil }
    guard let device = cbcache[uuid] as? NSDictionary else { return nil }
    return device["DeviceAddress"] as? String
}

func getNameFromMAC(_ mac: String) -> String? {
    guard let plist = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.Bluetooth.plist") else { return nil }
    guard let devcache = plist["DeviceCache"] as? NSDictionary else { return nil }
    guard let device = devcache[mac] as? NSDictionary else { return nil }
    if let name = device["Name"] as? String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed == "" { return nil }
        return trimmed
    }
    return nil
}

class Device: NSObject {
    let uuid : UUID!
    var peripheral : CBPeripheral?
    var manufacture : String?
    var model : String?
    var advData: Data?
    var rssi: Int = 0
    var scanTimer: Timer?
    var macAddr: String?
    var blName: String?
    
    override var description: String {
        get {
            if macAddr == nil || blName == nil {
                if let info = getLEDeviceInfoFromUUID(uuid.description) {
                    blName = info.name
                    macAddr = info.macAddr
                }
            }
            if macAddr == nil {
                macAddr = getMACFromUUID(uuid.description)
            }
            if let mac = macAddr {
                if blName == nil {
                    blName = getNameFromMAC(mac)
                }
                if let name = blName {
                    // If it's just "iPhone" or "iPad", there's a chance we can get the model name in the following code
                    if name != "iPhone" && name != "iPad" {
                        return name
                    }
                }
            }
            if let manu = manufacture {
                if let mod = model {
                    if manu == "Apple Inc." && appleDeviceNames[mod] != nil {
                        return appleDeviceNames[mod]!
                    }
                    return String(format: "%@/%@", manu, mod)
                } else {
                    return manu
                }
            }
            if let name = peripheral?.name {
                if name.trimmingCharacters(in: .whitespaces).count != 0 {
                    return name
                }
            }
            if let mod = model {
                return mod
            }
            // iBeacon
            if let adv = advData {
                if adv.count >= 25 {
                    var iBeaconPrefix : [uint16] = [0x004c, 0x01502]
                    if adv[0...3] == Data(bytes: &iBeaconPrefix, count: 4) {
                        let major = uint16(adv[20]) << 8 | uint16(adv[21])
                        let minor = uint16(adv[22]) << 8 | uint16(adv[23])
                        let tx = Int8(bitPattern: adv[24])
                        let distance = pow(10, Double(Int(tx) - rssi)/20.0)
                        let d = String(format:"%.1f", distance)
                        return "iBeacon [\(major), \(minor)] \(d)m"
                    }
                }
            }
            if let name = blName {
                return name
            }
            if let mac = macAddr {
                return mac // better than uuid
            }
            return uuid.description
        }
    }

    init(uuid _uuid: UUID) {
        uuid = _uuid
    }
}

protocol BLEDelegate: AnyObject {
    func newDevice(device: Device)
    func updateDevice(device: Device)
    func removeDevice(device: Device)
    func readingsChanged()
    func presenceUncertain()
    func updatePresence(presence: Bool, reason: String)
    func bluetoothStateChanged()
    func bluetoothPowerWarn()
}

private func acceptedRSSI(raw: Int, error: Error?) -> Int? {
    // Unavailable or failed measurements must not look like a nearby device.
    guard error == nil, raw < 0 else { return nil }
    return raw
}

// A picker entry can expire while the same peripheral is still being polled.
// Keep the connection, measurements and deadlines independent of that entry.
private final class DeviceMonitor {
    let id: UUID
    var peripheral: CBPeripheral?
    var state: ProximityState = .unknown
    var samples: [Int] = []
    var proximityTimer: Timer?
    var signalTimer: Timer?
    var activeModeTimer: Timer?
    var connectionTimer: Timer?
    var lastReadAt = 0.0

    init(_ id: UUID) { self.id = id }

    var reading: Int? {
        samples.isEmpty ? nil : samples.reduce(0, +) / samples.count
    }

    func clearConnection() {
        activeModeTimer?.invalidate()
        activeModeTimer = nil
        connectionTimer?.invalidate()
        connectionTimer = nil
        lastReadAt = 0
        peripheral = nil
    }

    func clearMeasurements() {
        samples.removeAll()
        proximityTimer?.invalidate()
        proximityTimer = nil
    }

    deinit {
        clearConnection()
        clearMeasurements()
        signalTimer?.invalidate()
    }
}

class BLE: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    let UNLOCK_DISABLED = 1
    let LOCK_DISABLED = -100
    var centralMgr: CBCentralManager!
    var devices: [UUID: Device] = [:]
    weak var delegate: BLEDelegate?
    private(set) var scanMode = false
    private(set) var rule: DeviceRule?
    private(set) var thresholds: [String: DeviceThresholds] = [:]
    private(set) var state: ProximityState = .unknown
    var presence: Bool { state == .near }
    private var monitors: [UUID: DeviceMonitor] = [:]
    private var suspended = false
    private var lastDecision: ProximityState = .unknown
    var lockRSSI = DeviceThresholds.defaults.lock {
        didSet {
            guard oldValue != lockRSSI else { return }
            if oldValue == LOCK_DISABLED { lastDecision = .unknown }
            let modeChanged = oldValue == LOCK_DISABLED || lockRSSI == LOCK_DISABLED
            refreshMeasurements { modeChanged || thresholds[$0] == nil }
        }
    }
    var unlockRSSI = DeviceThresholds.defaults.unlock {
        didSet {
            guard oldValue != unlockRSSI else { return }
            let modeChanged = oldValue == UNLOCK_DISABLED || unlockRSSI == UNLOCK_DISABLED
            refreshMeasurements { modeChanged || thresholds[$0] == nil }
        }
    }
    var proximityTimeout = 5.0 {
        didSet { if proximityTimeout != oldValue { refreshMeasurements() } }
    }
    var signalTimeout = 60.0 {
        didSet { if signalTimeout != oldValue { refreshMeasurements() } }
    }
    var powerWarn = true
    private(set) var passiveMode = false
    var thresholdRSSI = -70

    func reading(for id: UUID) -> Int? { monitors[id]?.reading }
    func state(for id: UUID) -> ProximityState { monitors[id]?.state ?? .unknown }
    func isActive(for id: UUID) -> Bool { monitors[id]?.activeModeTimer != nil }

    func name(for id: UUID) -> String? {
        for name in [devices[id]?.blName, monitors[id]?.peripheral?.name, devices[id]?.peripheral?.name,
                     devices[id]?.model, devices[id]?.manufacture] {
            if let value = name?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private func updateScanning() {
        guard centralMgr.state == .poweredOn else { return }
        let needed = !suspended && (scanMode || monitors.values.contains { $0.activeModeTimer == nil })
        if needed && !centralMgr.isScanning {
            centralMgr.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        } else if !needed && centralMgr.isScanning {
            centralMgr.stopScan()
        }
    }

    func startScanning() {
        scanMode = true
        updateScanning()
    }

    func stopScanning() {
        scanMode = false
        updateScanning()
    }

    private func disconnect(_ monitor: DeviceMonitor) {
        let peripheral = monitor.peripheral
        monitor.clearConnection()
        if let peripheral = peripheral, centralMgr.state == .poweredOn,
           peripheral.state == .connected || peripheral.state == .connecting {
            centralMgr.cancelPeripheralConnection(peripheral)
        }
    }

    func setPassiveMode(_ mode: Bool) {
        guard mode != passiveMode else { return }
        passiveMode = mode
        if mode {
            for monitor in monitors.values { disconnect(monitor) }
        }
        updateScanning()
        delegate?.readingsChanged()
    }

    func startMonitoring(_ newRule: DeviceRule?, thresholds: [String: DeviceThresholds] = [:]) {
        let ids = Set(newRule?.identifiers ?? [])
        guard let newRule = newRule, newRule.isValid,
              ids.allSatisfy({ UUID(uuidString: $0)?.uuidString == $0 }),
              thresholds.allSatisfy({ ids.contains($0.key) && $0.value.isValid }) else {
            rule = nil
            self.thresholds = [:]
            resetMonitoring()
            return
        }

        let previous = self.thresholds
        self.thresholds = thresholds
        if rule == newRule {
            refreshMeasurements { previous[$0] != thresholds[$0] }
        } else {
            rule = newRule
            resetMonitoring()
        }
    }

    func suspendMonitoring() {
        guard !suspended else { return }
        suspended = true
        clearPicker()
        resetMonitoring()
    }

    func resumeMonitoring() {
        guard suspended else { return }
        suspended = false
        resetMonitoring()
    }

    private func resetMonitoring() {
        let previous = Set(monitors.keys)
        for monitor in monitors.values { disconnect(monitor) }
        monitors.removeAll()
        state = .unknown
        lastDecision = .unknown
        if !suspended, let rule = rule {
            for id in rule.identifiers.compactMap(UUID.init(uuidString:)) {
                let monitor = DeviceMonitor(id)
                monitors[id] = monitor
                // Arm even if the peripheral never advertises.
                resetSignalTimer(monitor)
            }
        }
        delegate?.presenceUncertain()
        // A picker connection can suppress advertisements. Adopt only a new selection's
        // transport and request a fresh read, never the picker's cached signal.
        if !passiveMode && centralMgr.state == .poweredOn {
            for monitor in monitors.values where !previous.contains(monitor.id) {
                if let peripheral = devices[monitor.id]?.peripheral,
                   peripheral.state == .connected || peripheral.state == .connecting {
                    monitor.peripheral = peripheral
                    connect(peripheral, for: monitor)
                }
            }
        }
        updateScanning()
        delegate?.readingsChanged()
    }

    private func refreshMeasurements(where changed: (String) -> Bool = { _ in true }) {
        let affected = monitors.values.filter { changed($0.id.uuidString) }
        guard !affected.isEmpty else { return }
        // Revoke only affected evidence. An unchanged OR branch can still
        // satisfy the rule, and unrelated signal deadlines must not move.
        for monitor in affected {
            monitor.state = .unknown
            monitor.clearMeasurements()
            resetSignalTimer(monitor)
        }
        state = evaluatedState()
        if state == .unknown { delegate?.presenceUncertain() }
        delegate?.readingsChanged()
        guard centralMgr.state == .poweredOn else { return }
        for monitor in affected where monitor.activeModeTimer != nil {
            if let peripheral = monitor.peripheral, peripheral.state == .connected {
                peripheral.readRSSI()
            }
        }
    }

    private func evaluatedState() -> ProximityState {
        guard let rule = rule else { return .unknown }
        var states: [String: ProximityState] = [:]
        for (id, monitor) in monitors { states[id.uuidString] = monitor.state }
        return rule.evaluate(states)
    }

    private func publish(_ reason: String) {
        let next = evaluatedState()
        let previous = state
        state = next
        delegate?.readingsChanged()
        guard next != previous else { return }
        if next == .unknown {
            delegate?.presenceUncertain()
            return
        }
        // A temporary unknown branch must not repeat the same departure.
        if next == .away && lastDecision == .away { return }
        lastDecision = next
        delegate?.updatePresence(presence: presence, reason: reason)
    }

    private func resetSignalTimer(_ monitor: DeviceMonitor) {
        monitor.signalTimer?.invalidate()
        let timer = Timer(timeInterval: signalTimeout, repeats: false) { [weak self, weak monitor] timer in
            guard let self = self, let monitor = monitor, monitor.signalTimer === timer else { return }
            monitor.signalTimer = nil
            monitor.clearMeasurements()
            monitor.state = self.effectiveThresholds(for: monitor.id) == nil ? .unknown : .away
            self.publish("lost")
        }
        monitor.signalTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func effectiveThresholds(for id: UUID) -> DeviceThresholds? {
        guard lockRSSI != LOCK_DISABLED || unlockRSSI != UNLOCK_DISABLED else { return nil }
        let custom = thresholds[id.uuidString]
        let lock = custom?.lock ?? lockRSSI
        let unlock = custom?.unlock ?? unlockRSSI
        // Global switches govern every device. A single enabled action uses
        // its own threshold in both directions, including custom thresholds.
        let limits = DeviceThresholds(lock: lockRSSI == LOCK_DISABLED ? unlock : lock,
                                      unlock: unlockRSSI == UNLOCK_DISABLED ? lock : unlock)
        return limits.isValid ? limits : nil
    }

    private func record(_ rssi: Int, for monitor: DeviceMonitor) {
        let limits = effectiveThresholds(for: monitor.id)
        if let limits = limits, monitor.state != .near && rssi >= limits.unlock {
            monitor.state = .near
            monitor.clearMeasurements()
        }
        if monitor.samples.count >= 5 { monitor.samples.removeFirst() }
        monitor.samples.append(rssi)
        // An initial value in the hysteresis band authorizes neither action.
        let belowLock = limits.map { (monitor.reading ?? rssi) < $0.lock } ?? false
        if !belowLock {
            monitor.proximityTimer?.invalidate()
            monitor.proximityTimer = nil
        } else if monitor.state != .away && monitor.proximityTimer == nil {
            let timer = Timer(timeInterval: proximityTimeout, repeats: false) { [weak self, weak monitor] timer in
                guard let self = self, let monitor = monitor, monitor.proximityTimer === timer else { return }
                monitor.proximityTimer = nil
                monitor.state = .away
                self.publish("away")
            }
            monitor.proximityTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        resetSignalTimer(monitor)
        publish("close")
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            updateScanning()
            powerWarn = false
        } else {
            clearPicker()
            for monitor in monitors.values {
                monitor.clearConnection()
                monitor.clearMeasurements()
                // Keep the last valid signal's deadline, even during a radio outage.
                if monitor.state == .near { monitor.state = .unknown }
            }
            publish("lost")
            if central.state == .poweredOff && powerWarn {
                powerWarn = false
                delegate?.bluetoothPowerWarn()
            }
        }
        delegate?.bluetoothStateChanged()
    }

    private func clearPicker() {
        for device in Array(devices.values) { removeFromPicker(device) }
    }

    private func removeFromPicker(_ device: Device) {
        guard devices[device.uuid] === device else { return }
        device.scanTimer?.invalidate()
        device.scanTimer = nil
        devices.removeValue(forKey: device.uuid)
        if monitors[device.uuid] == nil, let peripheral = device.peripheral, centralMgr.state == .poweredOn {
            centralMgr.cancelPeripheralConnection(peripheral)
        }
        delegate?.removeDevice(device: device)
    }

    private func resetScanTimer(device: Device) {
        device.scanTimer?.invalidate()
        let timer = Timer(timeInterval: signalTimeout, repeats: false) { [weak self, weak device] timer in
            guard let device = device, device.scanTimer === timer else { return }
            self?.removeFromPicker(device)
        }
        device.scanTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func connect(_ peripheral: CBPeripheral, for monitor: DeviceMonitor) {
        guard monitors[monitor.id] === monitor, monitor.peripheral === peripheral,
              !passiveMode, centralMgr.state == .poweredOn else { return }
        if peripheral.state == .connected {
            startActiveRSSIPolling(peripheral, for: monitor)
            return
        }
        guard monitor.connectionTimer == nil,
              peripheral.state == .disconnected || peripheral.state == .connecting else { return }
        if peripheral.state == .disconnected {
            centralMgr.connect(peripheral, options: nil)
        }
        let timer = Timer(timeInterval: 60, repeats: false) { [weak self, weak monitor] timer in
            guard let self = self, let monitor = monitor, monitor.connectionTimer === timer else { return }
            self.disconnect(monitor)
            self.updateScanning()
        }
        monitor.connectionTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func startActiveRSSIPolling(_ peripheral: CBPeripheral, for monitor: DeviceMonitor) {
        guard monitor.activeModeTimer == nil, !passiveMode else { return }
        monitor.connectionTimer?.invalidate()
        monitor.connectionTimer = nil
        peripheral.delegate = self
        // A rejected initial sample gets retries but never refreshes this deadline.
        let startedAt = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self, weak monitor] timer in
            guard let self = self, let monitor = monitor, monitor.activeModeTimer === timer,
                  let peripheral = monitor.peripheral else { return }
            if ProcessInfo.processInfo.systemUptime > max(monitor.lastReadAt, startedAt) + 10 {
                self.disconnect(monitor)
                self.updateScanning()
                self.delegate?.readingsChanged()
            } else if peripheral.state == .connected {
                peripheral.readRSSI()
            } else {
                monitor.activeModeTimer?.invalidate()
                monitor.activeModeTimer = nil
                self.updateScanning()
                self.connect(peripheral, for: monitor)
                self.delegate?.readingsChanged()
            }
        }
        monitor.activeModeTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        updateScanning()
        delegate?.readingsChanged()
        peripheral.readRSSI()
    }

    // MARK: - CBCentralManagerDelegate

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        guard !suspended, central.state == .poweredOn, central.isScanning else { return }
        guard let rssi = acceptedRSSI(raw: RSSI.intValue, error: nil) else { return }
        let id = peripheral.identifier
        if let monitor = monitors[id], monitor.activeModeTimer == nil,
           monitor.peripheral == nil || monitor.peripheral === peripheral {
            monitor.peripheral = peripheral
            record(rssi, for: monitor)
            if !passiveMode { connect(peripheral, for: monitor) }
        }

        guard scanMode else { return }
        if let uuids = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID],
           uuids.contains(ExposureNotification) { return }
        if let device = devices[id] {
            device.rssi = rssi
            delegate?.updateDevice(device: device)
            resetScanTimer(device: device)
        } else if rssi >= thresholdRSSI {
            let device = Device(uuid: id)
            device.peripheral = peripheral
            device.rssi = rssi
            device.blName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
            device.advData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
            devices[id] = device
            if !passiveMode && monitors[id] == nil { central.connect(peripheral, options: nil) }
            delegate?.newDevice(device: device)
            resetScanTimer(device: device)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard !suspended, central.state == .poweredOn, peripheral.state == .connected else { return }
        let id = peripheral.identifier
        let inspecting = scanMode && devices[id]?.peripheral === peripheral && !passiveMode
        if inspecting {
            peripheral.delegate = self
            peripheral.discoverServices([DeviceInformation])
        }
        if !passiveMode, let monitor = monitors[id], monitor.peripheral === peripheral {
            startActiveRSSIPolling(peripheral, for: monitor)
        } else if !inspecting {
            central.cancelPeripheralConnection(peripheral)
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        connectionEnded(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        connectionEnded(peripheral)
    }

    private func connectionEnded(_ peripheral: CBPeripheral) {
        guard let monitor = monitors[peripheral.identifier], monitor.peripheral === peripheral,
              peripheral.state == .disconnected else { return }
        monitor.clearConnection()
        updateScanning()
        delegate?.readingsChanged()
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard !suspended, !passiveMode, centralMgr.state == .poweredOn,
              let monitor = monitors[peripheral.identifier], monitor.peripheral === peripheral,
              monitor.activeModeTimer != nil, peripheral.state == .connected else { return }
        guard let rssi = acceptedRSSI(raw: RSSI.intValue, error: error) else { return }
        monitor.lastReadAt = ProcessInfo.processInfo.systemUptime
        record(rssi, for: monitor)
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverServices error: Error?) {
        if let services = peripheral.services {
            for service in services {
                if service.uuid == DeviceInformation {
                    peripheral.discoverCharacteristics([ManufacturerName, ModelName], for: service)
                }
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService,
                    error: Error?)
    {
        if let chars = service.characteristics {
            for chara in chars {
                if chara.uuid == ManufacturerName || chara.uuid == ModelName {
                    peripheral.readValue(for:chara)
                }
            }
        }
    }
    
    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?)
    {
        if let value = characteristic.value {
            let str: String? = String(data: value, encoding: .utf8)
            if let s = str {
                if let device = devices[peripheral.identifier], device.peripheral === peripheral {
                    if characteristic.uuid == ManufacturerName {
                        device.manufacture = s
                        delegate?.updateDevice(device: device)
                    }
                    if characteristic.uuid == ModelName {
                        device.model = s
                        delegate?.updateDevice(device: device)
                    }
                    if device.manufacture != nil && device.model != nil && monitors[peripheral.identifier] == nil {
                        centralMgr.cancelPeripheralConnection(peripheral)
                    }
                }
            }
        }
    }
    
    func peripheral(_ peripheral: CBPeripheral,
                    didModifyServices invalidatedServices: [CBService])
    {
        peripheral.discoverServices([DeviceInformation])
    }
    //MARK:CBPeripheralDelegate end -

    override init() {
        super.init()
        centralMgr = CBCentralManager(delegate: self, queue: nil)
    }
}
