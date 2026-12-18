import Cocoa
import ServiceManagement

// Settings window: saved devices on the left; on the right, the selected device's
// Wi-Fi rules and the settings of the selected rule.
class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let app: AppDelegate
    var ble: BLE { return app.ble }

    // Devices
    let deviceTable = NSTableView()
    let removeDeviceButton = NSButton()
    let useDeviceButton = NSButton()

    // Rules
    let rulesTitle = NSTextField(labelWithString: "")
    let currentNetworkLabel = NSTextField(labelWithString: "")
    let locationButton = NSButton()
    let ruleTable = NSTableView()
    let addNetworkButton = NSButton()
    let removeNetworkButton = NSButton()

    // Rule editor
    var editor: NSStackView!
    let lockBox = NSButton()
    let lockRSSIPopup = NSPopUpButton()
    let lockDelayPopup = NSPopUpButton()
    let unlockBox = NSButton()
    let unlockRSSIPopup = NSPopUpButton()
    let timeoutPopup = NSPopUpButton()
    var optionBoxes: [NSButton] = []
    let options: [(String, WritableKeyPath<Rule, Bool>)] = [
        ("wake_on_proximity", \Rule.wakeOnProximity),
        ("wake_without_unlocking", \Rule.wakeWithoutUnlocking),
        ("pause_now_playing", \Rule.pauseMusic),
        ("use_screensaver_to_lock", \Rule.screensaver),
        ("sleep_display", \Rule.sleepDisplay),
        ("passive_mode", \Rule.passiveMode),
    ]

    // Add-device sheet
    var addSheet: NSWindow?
    let scanTable = NSTableView()
    let thresholdField = NSTextField()
    var scanRows: [Device] = []
    var scanDirty = false
    var scanTimer: Timer?
    var reloading = false

    init(app: AppDelegate) {
        self.app = app
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 660),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = t("settings_title")
        super.init(window: window)
        window.delegate = self

        let root = NSStackView(views: [devicesColumn(), rulesColumn()])
        root.orientation = .horizontal
        root.alignment = .top
        root.spacing = 24
        root.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            root.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -20),
            root.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -20),
        ])
        window.contentView = content
        window.center()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show() {
        if deviceTable.selectedRow < 0, let i = app.savedDevices.firstIndex(where: { $0.uuid == ble.monitoredUUID?.uuidString }) ?? (app.savedDevices.isEmpty ? nil : 0) {
            deviceTable.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
        }
        reload()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    // Called by the app delegate whenever devices, rules or the Wi-Fi network change.
    func stateChanged() {
        reload()
    }

    // MARK: Helpers

    func label(_ text: String, bold: Bool = false) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        if bold {
            l.font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
        }
        return l
    }

    func button(_ b: NSButton, _ title: String, _ action: Selector) -> NSButton {
        b.title = title
        b.bezelStyle = .rounded
        b.target = self
        b.action = action
        return b
    }

    func checkbox(_ b: NSButton, _ title: String, _ action: Selector) -> NSButton {
        b.setButtonType(.switch)
        b.title = title
        b.target = self
        b.action = action
        return b
    }

    func hstack(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.spacing = spacing
        return s
    }

    func vstack(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = spacing
        return s
    }

    func scrolling(_ table: NSTableView, width: CGFloat, height: CGFloat) -> NSScrollView {
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.widthAnchor.constraint(equalToConstant: width).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
        return scroll
    }

    func addColumn(_ table: NSTableView, _ id: String, _ title: String, width: CGFloat) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        column.title = title
        column.width = width
        table.addTableColumn(column)
    }

    func fillPopup(_ popup: NSPopUpButton, _ items: [(String, Int)], _ action: Selector) {
        popup.removeAllItems()
        popup.autoenablesItems = false
        for (title, tag) in items {
            popup.addItem(withTitle: title)
            popup.lastItem?.tag = tag
        }
        popup.target = self
        popup.action = action
    }

    func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: 540).isActive = true
        return box
    }

    // MARK: Devices column

    func devicesColumn() -> NSView {
        addColumn(deviceTable, "name", t("column_device"), width: 220)
        deviceTable.headerView = nil
        deviceTable.target = self
        deviceTable.doubleAction = #selector(useSelectedDevice)

        let launchBox = checkbox(NSButton(), t("launch_at_login"), #selector(toggleLaunchAtLogin))
        launchBox.state = app.prefs.bool(forKey: "launchAtLogin") ? .on : .off
        let passwordButton = NSButton(title: t("set_password"), target: app, action: #selector(AppDelegate.askPassword))

        return vstack([
            label(t("column_device"), bold: true),
            scrolling(deviceTable, width: 240, height: 300),
            hstack([button(NSButton(), t("add_device"), #selector(showAddDevice)),
                    button(removeDeviceButton, t("remove"), #selector(removeSelectedDevice))]),
            button(useDeviceButton, t("use_selected_device"), #selector(useSelectedDevice)),
            NSView(),
            passwordButton,
            launchBox,
        ])
    }

    var selectedDeviceIndex: Int? {
        let row = deviceTable.selectedRow
        return row >= 0 && row < app.savedDevices.count ? row : nil
    }

    @objc func useSelectedDevice() {
        guard let i = selectedDeviceIndex, let uuid = UUID(uuidString: app.savedDevices[i].uuid) else { return }
        app.selectDevice(uuid: uuid)
    }

    @objc func removeSelectedDevice() {
        guard let i = selectedDeviceIndex else { return }
        let device = app.savedDevices[i]
        let alert = NSAlert()
        alert.messageText = String(format: t("remove_device_confirm"), device.name)
        alert.addButton(withTitle: t("remove"))
        alert.addButton(withTitle: t("cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var devices = app.savedDevices
        devices.remove(at: i)
        app.savedDevices = devices
        if device.uuid == ble.monitoredUUID?.uuidString {
            app.stopMonitoring()
        }
    }

    @objc func toggleLaunchAtLogin(_ sender: NSButton) {
        let value = sender.state == .on
        app.prefs.set(value, forKey: "launchAtLogin")
        SMLoginItemSetEnabled(Bundle.main.bundleIdentifier! + ".Launcher" as CFString, value)
    }

    // MARK: Rules column

    func rulesColumn() -> NSView {
        addColumn(ruleTable, "ssid", t("column_network"), width: 520)
        ruleTable.headerView = nil
        rulesTitle.font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
        _ = button(locationButton, t("wifi_allow_location"), #selector(allowLocation))

        let rssiSteps = stride(from: -30, to: -100, by: -5).map { (String(format: "%ddBm", $0), $0) }
        fillPopup(lockRSSIPopup, rssiSteps, #selector(ruleEdited))
        fillPopup(unlockRSSIPopup, rssiSteps, #selector(ruleEdited))
        let s = t("seconds"), m = t("minute"), ms = t("minutes")
        fillPopup(lockDelayPopup, [("2 " + s, 2), ("5 " + s, 5), ("15 " + s, 15), ("30 " + s, 30),
                                   ("1 " + m, 60), ("2 " + ms, 120), ("5 " + ms, 300)], #selector(ruleEdited))
        fillPopup(timeoutPopup, [("30 " + s, 30), ("1 " + m, 60), ("2 " + ms, 120),
                                 ("5 " + ms, 300), ("10 " + ms, 600)], #selector(ruleEdited))

        let grid = NSGridView(views: [
            [checkbox(lockBox, t("column_auto_lock"), #selector(ruleEdited)),
             label(t("lock_rssi") + ":"), lockRSSIPopup, label(t("lock_delay") + ":"), lockDelayPopup],
            [checkbox(unlockBox, t("column_auto_unlock"), #selector(ruleEdited)),
             label(t("unlock_rssi") + ":"), unlockRSSIPopup, NSGridCell.emptyContentView, NSGridCell.emptyContentView],
            [NSGridCell.emptyContentView, label(t("timeout") + ":"), timeoutPopup,
             NSGridCell.emptyContentView, NSGridCell.emptyContentView],
        ])
        grid.rowAlignment = .firstBaseline
        grid.column(at: 1).xPlacement = .trailing
        grid.column(at: 3).xPlacement = .trailing

        optionBoxes = options.map { checkbox(NSButton(), t($0.0), #selector(ruleEdited)) }
        // Each option with a short grey explanation under it, and a longer one as a tooltip.
        let optionViews: [NSView] = zip(options, optionBoxes).map { option, box in
            box.toolTip = t(option.0 + "_tip")
            let hint = NSTextField(wrappingLabelWithString: t(option.0 + "_hint"))
            hint.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            hint.textColor = .secondaryLabelColor
            hint.toolTip = box.toolTip
            hint.translatesAutoresizingMaskIntoConstraints = false
            hint.widthAnchor.constraint(equalToConstant: 230).isActive = true
            let indented = hstack([NSView(), hint], spacing: 0)
            indented.views[0].widthAnchor.constraint(equalToConstant: 20).isActive = true
            return vstack([box, indented], spacing: 1)
        }
        let half = (optionViews.count + 1) / 2
        let optionColumns = hstack([vstack(Array(optionViews[..<half]), spacing: 10),
                                    vstack(Array(optionViews[half...]), spacing: 10)], spacing: 30)
        optionColumns.alignment = .top
        editor = vstack([grid, optionColumns], spacing: 14)

        return vstack([
            rulesTitle,
            hstack([currentNetworkLabel, locationButton]),
            scrolling(ruleTable, width: 540, height: 150),
            hstack([button(addNetworkButton, t("wifi_add_current"), #selector(addCurrentNetwork)),
                    button(removeNetworkButton, t("remove"), #selector(removeSelectedNetwork))]),
            separator(),
            editor,
        ], spacing: 10)
    }

    // Index into the device's rules; nil when "Other networks" or nothing is selected.
    var selectedRuleIndex: Int? {
        guard let d = selectedDeviceIndex else { return nil }
        let row = ruleTable.selectedRow
        return row >= 0 && row < app.savedDevices[d].rules.count ? row : nil
    }

    var selectedRule: Rule? {
        guard let d = selectedDeviceIndex, ruleTable.selectedRow >= 0 else { return nil }
        let device = app.savedDevices[d]
        return selectedRuleIndex.map { device.rules[$0] } ?? device.other
    }

    func updateSelectedRule(_ change: (inout Rule) -> Void) {
        guard let d = selectedDeviceIndex, ruleTable.selectedRow >= 0 else { return }
        var devices = app.savedDevices
        if let r = selectedRuleIndex {
            change(&devices[d].rules[r])
        } else {
            change(&devices[d].other)
        }
        app.savedDevices = devices
    }

    @objc func allowLocation() {
        app.openLocationSettings()
    }

    @objc func addCurrentNetwork() {
        guard let d = selectedDeviceIndex, let ssid = app.currentSSID() else { return }
        var devices = app.savedDevices
        guard !devices[d].rules.contains(where: { $0.ssid == ssid }) else { return }
        // Start from the device's current "other networks" settings.
        var rule = devices[d].other
        rule.ssid = ssid
        devices[d].rules.append(rule)
        app.savedDevices = devices
        ruleTable.selectRowIndexes(IndexSet(integer: devices[d].rules.count - 1), byExtendingSelection: false)
        refreshEditor()
    }

    @objc func removeSelectedNetwork() {
        guard let d = selectedDeviceIndex, let r = selectedRuleIndex else { return }
        var devices = app.savedDevices
        devices[d].rules.remove(at: r)
        app.savedDevices = devices
    }

    @objc func ruleEdited(_ sender: Any) {
        updateSelectedRule { rule in
            rule.lock = lockBox.state == .on
            rule.unlock = unlockBox.state == .on
            rule.lockRSSI = lockRSSIPopup.selectedTag()
            rule.unlockRSSI = unlockRSSIPopup.selectedTag()
            // Unlock must happen at a signal at least as strong as the lock signal.
            if rule.lockRSSI > rule.unlockRSSI {
                if (sender as? NSPopUpButton) == lockRSSIPopup {
                    rule.unlockRSSI = rule.lockRSSI
                } else {
                    rule.lockRSSI = rule.unlockRSSI
                }
            }
            rule.lockDelay = lockDelayPopup.selectedTag()
            rule.timeout = timeoutPopup.selectedTag()
            for (i, option) in options.enumerated() {
                rule[keyPath: option.1] = optionBoxes[i].state == .on
            }
        }
    }

    // MARK: Refresh

    func reload() {
        reloading = true
        defer { reloading = false }
        let deviceRow = deviceTable.selectedRow
        let ruleRow = ruleTable.selectedRow
        deviceTable.reloadData()
        if deviceRow >= 0 && deviceRow < deviceTable.numberOfRows {
            deviceTable.selectRowIndexes(IndexSet(integer: deviceRow), byExtendingSelection: false)
        }
        ruleTable.reloadData()
        if ruleTable.numberOfRows > 0 {
            // Keep the selected rule; otherwise select "Other networks" so the editor is usable.
            let row = ruleRow >= 0 && ruleRow < ruleTable.numberOfRows ? ruleRow : ruleTable.numberOfRows - 1
            ruleTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        refreshDeviceButtons()
        refreshRules()
        refreshEditor()
    }

    func refreshDeviceButtons() {
        let d = selectedDeviceIndex
        removeDeviceButton.isEnabled = d != nil
        useDeviceButton.isEnabled = d != nil && app.savedDevices[d!].uuid != ble.monitoredUUID?.uuidString
    }

    func refreshRules() {
        let ssid = app.currentSSID()
        if let s = ssid {
            currentNetworkLabel.stringValue = String(format: t("wifi_current"), s)
        } else {
            currentNetworkLabel.stringValue = app.locationAuthorized ? t("wifi_not_connected") : t("wifi_name_unavailable")
        }
        locationButton.isHidden = app.locationAuthorized
        guard let d = selectedDeviceIndex else {
            rulesTitle.stringValue = t("select_device_hint")
            addNetworkButton.isEnabled = false
            removeNetworkButton.isEnabled = false
            return
        }
        let device = app.savedDevices[d]
        rulesTitle.stringValue = String(format: t("rules_for_device"), device.name)
        addNetworkButton.isEnabled = ssid != nil && !device.rules.contains(where: { $0.ssid == ssid })
        removeNetworkButton.isEnabled = selectedRuleIndex != nil
    }

    func refreshEditor() {
        let rule = selectedRule
        for view in [lockBox, unlockBox, lockRSSIPopup, unlockRSSIPopup, lockDelayPopup, timeoutPopup] + optionBoxes {
            view.isEnabled = rule != nil
        }
        guard let r = rule else { return }
        lockBox.state = r.lock ? .on : .off
        unlockBox.state = r.unlock ? .on : .off
        lockRSSIPopup.selectItem(withTag: r.lockRSSI)
        unlockRSSIPopup.selectItem(withTag: r.unlockRSSI)
        lockDelayPopup.selectItem(withTag: r.lockDelay)
        timeoutPopup.selectItem(withTag: r.timeout)
        lockRSSIPopup.isEnabled = r.lock
        lockDelayPopup.isEnabled = r.lock
        unlockRSSIPopup.isEnabled = r.unlock
        for (i, option) in options.enumerated() {
            optionBoxes[i].state = r[keyPath: option.1] ? .on : .off
        }
    }

    // MARK: Add-device sheet

    @objc func showAddDevice() {
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        if scanTable.tableColumns.isEmpty {
            addColumn(scanTable, "name", t("column_device"), width: 380)
            addColumn(scanTable, "rssi", t("column_signal"), width: 80)
            scanTable.target = self
            scanTable.doubleAction = #selector(addScannedDevice)
            thresholdField.target = self
            thresholdField.action = #selector(setThreshold)
            thresholdField.widthAnchor.constraint(equalToConstant: 60).isActive = true
        }
        thresholdField.stringValue = String(ble.thresholdRSSI)
        let hint = label(t("devices_hint"))
        hint.textColor = .secondaryLabelColor
        let cancel = NSButton(title: t("cancel"), target: self, action: #selector(closeAddDevice))
        cancel.keyEquivalent = "\u{1b}"
        let add = NSButton(title: t("add_device"), target: self, action: #selector(addScannedDevice))
        add.keyEquivalent = "\r"
        let stack = vstack([
            label(t("nearby_devices"), bold: true),
            scrolling(scanTable, width: 480, height: 250),
            hint,
            hstack([label(t("set_rssi_threshold") + ":"), thresholdField, NSView(), cancel, add]),
        ])
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -20),
        ])
        sheet.contentView = content
        addSheet = sheet

        scanRows = []
        scanTable.reloadData()
        ble.startScanning()
        scanTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true, block: { _ in
            if self.scanDirty {
                self.reloadScan()
            }
        })
        window?.beginSheet(sheet, completionHandler: nil)
    }

    // Called by the app delegate when scanning finds or updates a device.
    func devicesChanged() {
        scanDirty = true
    }

    func scanName(_ device: Device) -> String {
        if let mac = device.macAddr {
            return String(format: "%@ (%@)", device.description, mac.replacingOccurrences(of: "-", with: ":").uppercased())
        }
        return device.description
    }

    func reloadScan() {
        scanDirty = false
        let selected = scanTable.selectedRow >= 0 && scanTable.selectedRow < scanRows.count ? scanRows[scanTable.selectedRow].uuid : nil
        scanRows = ble.devices.values.sorted { a, b in
            let order = a.description.localizedStandardCompare(b.description)
            return order != .orderedSame ? order == .orderedAscending : a.uuid.uuidString < b.uuid.uuidString
        }
        scanTable.reloadData()
        if let uuid = selected, let row = scanRows.firstIndex(where: { $0.uuid == uuid }) {
            scanTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    @objc func setThreshold(_ sender: NSTextField) {
        guard let value = Int(sender.stringValue.trimmingCharacters(in: .whitespaces)), value < 0, value > -128 else {
            NSSound.beep()
            sender.stringValue = String(ble.thresholdRSSI)
            return
        }
        ble.thresholdRSSI = value
        app.prefs.set(value, forKey: "thresholdRSSI")
    }

    @objc func addScannedDevice() {
        let row = scanTable.selectedRow
        guard row >= 0 && row < scanRows.count else {
            NSSound.beep()
            return
        }
        let found = scanRows[row]
        var devices = app.savedDevices
        if !devices.contains(where: { $0.uuid == found.uuid.uuidString }) {
            devices.append(SavedDevice(uuid: found.uuid.uuidString, name: found.description, rules: [], other: Rule()))
            app.savedDevices = devices
        }
        closeAddDevice()
        if let i = app.savedDevices.firstIndex(where: { $0.uuid == found.uuid.uuidString }) {
            deviceTable.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
        }
        // The first device becomes the monitored one right away.
        if ble.monitoredUUID == nil {
            app.selectDevice(uuid: found.uuid)
        }
    }

    @objc func closeAddDevice() {
        scanTimer?.invalidate()
        scanTimer = nil
        ble.stopScanning()
        if let sheet = addSheet {
            window?.endSheet(sheet)
        }
        addSheet = nil
    }

    // MARK: Table data

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView == deviceTable {
            return app.savedDevices.count
        } else if tableView == ruleTable {
            guard let d = selectedDeviceIndex else { return 0 }
            return app.savedDevices[d].rules.count + 1
        }
        return scanRows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        var text = ""
        var bold = false
        if tableView == deviceTable {
            let device = app.savedDevices[row]
            let active = device.uuid == ble.monitoredUUID?.uuidString
            text = (active ? "✓ " : "") + device.name
            bold = active
        } else if tableView == ruleTable {
            guard let d = selectedDeviceIndex else { return nil }
            let device = app.savedDevices[d]
            let rule = row < device.rules.count ? device.rules[row] : device.other
            text = rule.ssid ?? t("rule_other_networks")
            var flags: [String] = []
            if !rule.lock { flags.append(t("status_lock_off")) }
            if !rule.unlock { flags.append(t("status_unlock_off")) }
            if !flags.isEmpty {
                text += " – " + flags.joined(separator: ", ")
            }
            // Mark the rule that applies right now.
            let current = app.currentSSID()
            let applies = rule.ssid != nil ? rule.ssid == current : !device.rules.contains(where: { $0.ssid == current })
            bold = applies && device.uuid == ble.monitoredUUID?.uuidString
        } else {
            let device = scanRows[row]
            text = tableColumn?.identifier.rawValue == "rssi" ? String(format: "%ddBm", device.rssi) : scanName(device)
        }
        let l = label(text, bold: bold)
        l.lineBreakMode = .byTruncatingTail
        return l
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !reloading, let table = notification.object as? NSTableView else { return }
        if table == deviceTable {
            ruleTable.reloadData()
            if ruleTable.numberOfRows > 0 {
                ruleTable.selectRowIndexes(IndexSet(integer: ruleTable.numberOfRows - 1), byExtendingSelection: false)
            }
            refreshDeviceButtons()
            refreshRules()
            refreshEditor()
        } else if table == ruleTable {
            refreshRules()
            refreshEditor()
        }
    }
}
