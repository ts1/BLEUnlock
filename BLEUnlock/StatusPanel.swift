import Cocoa
import Combine
import CoreBluetooth
import SwiftUI

extension AppDelegate: NSPopoverDelegate {
    var showsWakeOnly: Bool { prefs.bool(forKey: "wakeWithoutUnlocking") }
    var wakeOnlyDisabled: Bool { showsWakeOnly && !prefs.bool(forKey: "wakeOnProximity") }

    func installStatusMenu() {
        guard #available(macOS 12, *), let button = statusItem.button else {
            statusItem.menu = mainMenu
            return
        }
        // The panel opens the same menus outside their usual responder chain.
        for menu in [mainMenu, lockRSSIMenu, unlockRSSIMenu, lockDelayMenu, timeoutMenu] {
            for item in menu.items where item.action != nil && !item.hasSubmenu {
                item.target = item.action == #selector(NSApplication.terminate(_:)) ? NSApp : self
            }
        }
        button.target = self
        button.action = #selector(toggleStatusPanel(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityLabel(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
        menuPopover.delegate = self
        menuPopover.behavior = .transient
        menuPopover.animates = false
    }

    func popoverDidClose(_ notification: Notification) {
        panelChanged = nil
        // On hosted menu bars, AppKit dismisses on mouse-down before forwarding
        // the same click to our status button. Consume only that toggle.
        if let window = statusItem.button?.window, NSEvent.pressedMouseButtons == 1,
           window.frame.contains(NSEvent.mouseLocation) {
            statusClickDismissal = ProcessInfo.processInfo.systemUptime
        }
    }

    @available(macOS 12, *)
    @objc private func toggleStatusPanel(_ button: NSStatusBarButton) {
        let event = NSApp.currentEvent
        defer { statusClickDismissal = nil }
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            menuPopover.close()
            mainMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
            return
        }
        if let dismissed = statusClickDismissal, event?.type == .leftMouseUp,
           ProcessInfo.processInfo.systemUptime - dismissed < NSEvent.doubleClickInterval { return }
        if menuPopover.isShown {
            menuPopover.close()
            return
        }
        let model = PanelModel(app: self)
        panelChanged = { [weak model] in
            guard let model = model, model.app.menuPopover.isShown else { return }
            model.objectWillChange.send()
        }
        let host = NSHostingController(rootView: StatusPanel(model: model))
        menuPopover.contentViewController = host
        // AppKit otherwise anchors the initial 320 pt hosting view before SwiftUI lays it out.
        menuPopover.contentSize = host.view.fittingSize
        NSApp.activate(ignoringOtherApps: true)
        menuPopover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if let window = menuPopover.contentViewController?.view.window {
            window.makeKey()
            if event?.type == .leftMouseUp { window.makeFirstResponder(nil) }
        }
    }
}

@available(macOS 12, *)
private final class PanelModel: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    unowned let app: AppDelegate

    init(app: AppDelegate) { self.app = app }

    var signal: PanelSignal {
        let id = app.monitoredIDs.first
        return PanelSignal(powered: app.ble.centralMgr.state == .poweredOn,
                           selected: id != nil, state: app.ble.state,
                           sample: id.flatMap(app.ble.reading(for:)))
    }

    var deviceName: String {
        guard let uuid = app.monitoredIDs.first else { return t("panel_choose") }
        return app.ruleNames[uuid.uuidString] ?? app.ble.name(for: uuid) ?? t("panel_monitored")
    }

    func pick(_ menu: NSMenu) {
        // Position keyboard-initiated menus inside the panel even if the pointer is elsewhere.
        guard let view = app.menuPopover.contentViewController?.view else { return }
        var point = view.convert(view.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        if !view.bounds.contains(point) {
            point = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        }
        menu.popUp(positioning: nil, at: point, in: view)
        objectWillChange.send()
    }

    func perform(_ action: () -> Void) {
        app.menuPopover.close()
        action()
    }

    // Keep the existing selectors as the sole writers of defaults and their side effects.
    func binding(_ action: Selector) -> Binding<Bool> {
        let item = app.mainMenu.items.first { $0.action == action }
        return Binding(get: { item?.state == .on }, set: { value in
            guard let item = item, value != (item.state == .on) else { return }
            NSApp.sendAction(action, to: self.app, from: item)
            self.objectWillChange.send()
        })
    }
}

@available(macOS 12, *)
private struct StatusPanel: View {
    enum Page { case status, behavior, settings }
    @State private var page = Page.status
    @FocusState private var focusedPage: Page?
    @ObservedObject var model: PanelModel
    private var app: AppDelegate { model.app }
    private var ble: BLE { app.ble }
    private var accent: Color { .accentColor }

    var body: some View {
        VStack(spacing: 14) {
            header
            HStack(spacing: 2) {
                tab(.status, t("panel_status"), "waveform")
                tab(.behavior, t("panel_behavior"), "slider.horizontal.3")
                tab(.settings, t("panel_settings"), "gearshape")
            }
            .padding(3)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 11))
            Group {
                switch page {
                case .status: status
                case .behavior: behavior
                case .settings: settings
                }
            }
            footer
        }
        .padding(16)
        .frame(width: 364)
        .fixedSize(horizontal: false, vertical: true)
        .onExitCommand { app.menuPopover.close() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 32, height: 32)
            Text(verbatim: Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "")
                .font(.system(size: 16, weight: .semibold))
            Spacer(minLength: 0)
            if app.invalidRule {
                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
            } else if ble.centralMgr.state != .poweredOn {
                badge(t("panel_bluetooth"), .orange)
            } else if app.monitoredIDs.count > 1 {
                switch ble.state {
                case .near: badge(t("rule_match"), .green)
                case .away: badge(t("rule_miss"), .orange)
                case .unknown: badge(t("rule_pending"), .secondary)
                }
            } else {
                switch model.signal {
                case .unavailable: badge(t("panel_bluetooth"), .orange)
                case .unconfigured: badge(t("device_not_set"), .secondary)
                case .waiting, .undecided: badge(t("panel_waiting"), .secondary)
                case .lost: badge(t("not_detected"), .orange)
                case .nearby: badge(t("panel_nearby"), .green)
                case .away: badge(t("panel_away"), .orange)
                }
            }
        }
    }

    private func badge(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(.system(size: 12, weight: .medium))
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(color.opacity(0.12), in: Capsule())
    }

    private func tab(_ id: Page, _ title: String, _ icon: String) -> some View {
        Button {
            page = id
            if focusedPage != nil { focusedPage = id }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                Text(title).lineLimit(1).minimumScaleFactor(0.85)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(page == id ? accent : .secondary)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(page == id ? accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focusedPage, equals: id)
        .accessibilityAddTraits(page == id ? .isSelected : [])
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 12) {
            card {
                if app.invalidRule {
                    Text(t("rule_invalid")).foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true).padding(.vertical, 8)
                } else if app.monitoredIDs.count > 1, let rule = ble.rule {
                    groupStatus(rule)
                } else {
                    singleDevice
                }
                Divider()
                action(t("rule_edit"), "slider.horizontal.3", nil, app.showRuleEditor)
            }

            card {
                if !ble.thresholds.isEmpty {
                    Text(t("threshold_global")).font(.caption.weight(.semibold)).foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                }
                choice(t("panel_lock"), "lock", threshold(ble.lockRSSI, ble.LOCK_DISABLED), app.lockRSSIMenu)
                Divider()
                let wakeOnly = app.showsWakeOnly
                let value = threshold(ble.unlockRSSI, ble.UNLOCK_DISABLED)
                choice(wakeOnly ? t("panel_wake") : t("panel_unlock"), wakeOnly ? "sun.max" : "lock.open",
                       app.wakeOnlyDisabled && ble.unlockRSSI != ble.UNLOCK_DISABLED ? "\(t("panel_off")) · \(value)" : value,
                       app.unlockRSSIMenu)
            }
            Text(t("panel_signal_hint")).font(.caption).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var singleDevice: some View {
        Button { model.pick(app.deviceMenu) } label: {
            HStack(spacing: 10) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundColor(accent)
                    .frame(width: 38, height: 38)
                    .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text(t("device")).font(.caption).foregroundColor(.secondary)
                    Text(model.deviceName).font(.headline).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                chevron
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(t("panel_choose"))
        if let id = app.monitoredIDs.first, let pair = ble.thresholds[id.uuidString] {
            HStack {
                Text(t("threshold_custom")).font(.caption.weight(.medium))
                Spacer()
                thresholdSummary(pair)
            }
            .padding(.bottom, 8)
        }
        if let reading = model.signal.reading {
            Divider()
            HStack {
                Text(t("panel_signal"))
                Text(app.monitoredIDs.first.map(ble.isActive(for:)) == true ? t("panel_active") : t("panel_passive"))
                    .font(.caption).foregroundColor(.secondary)
                Spacer()
                Text(verbatim: "\(reading) dBm").monospacedDigit().fontWeight(.semibold)
            }
            .padding(.top, 10)
            ProgressView(value: model.signal.fraction)
                .tint(accent).padding(.top, 5).padding(.bottom, 9)
                .accessibilityHidden(true)
        }
    }

    private func thresholdSummary(_ pair: DeviceThresholds) -> some View {
        let lock = ble.lockRSSI == ble.LOCK_DISABLED ? t("panel_off") : "\(pair.lock) dBm"
        let title = app.showsWakeOnly ? t("panel_wake") : t("threshold_unlock")
        let off = ble.unlockRSSI == ble.UNLOCK_DISABLED || app.wakeOnlyDisabled
        let unlock = off ? t("panel_off") : "\(pair.unlock) dBm"
        return HStack(spacing: 12) {
            Label(lock, systemImage: "lock").accessibilityLabel(t("threshold_lock") + " " + lock)
            Label(unlock, systemImage: app.showsWakeOnly ? "sun.max" : "lock.open")
                .accessibilityLabel(title + " " + unlock)
        }.font(.caption.monospacedDigit()).foregroundColor(.secondary)
    }

    private func groupStatus(_ rule: DeviceRule) -> some View {
        let ids = app.monitoredIDs
        let custom = !ble.thresholds.isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            Text(rule.summary(all: t("rule_and"), any: t("rule_or")) { id in
                UUID(uuidString: id).map(app.displayName) ?? t("rule_unnamed")
            })
            .font(.headline).lineLimit(3)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(ids, id: \.self) { id in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 7) {
                                Text(app.displayName(id)).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                if let value = ble.reading(for: id) {
                                    Text(verbatim: "\(value) dBm").monospacedDigit().foregroundColor(.secondary)
                                }
                                switch ble.state(for: id) {
                                case .near: badge(t("panel_nearby"), .green)
                                case .away: badge(ble.reading(for: id) == nil ? t("not_detected") : t("panel_away"), .orange)
                                case .unknown: badge(t("panel_waiting"), .secondary)
                                }
                            }
                            if custom {
                                if let pair = ble.thresholds[id.uuidString] {
                                    thresholdSummary(pair).help(t("threshold_custom"))
                                } else {
                                    Text(t("threshold_defaults")).font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }
                        .frame(height: custom ? 48 : 32)
                    }
                }
            }
            .frame(height: custom ? CGFloat(min(ids.count, 3)) * 48 : CGFloat(min(ids.count, 5)) * 32)
        }
        .padding(.vertical, 8)
    }

    private var behavior: some View {
        VStack(spacing: 12) {
            card {
                choice(t("lock_delay"), "timer", duration(ble.proximityTimeout, app.lockDelayMenu), app.lockDelayMenu)
                Divider()
                choice(t("timeout"), "antenna.radiowaves.left.and.right",
                       duration(ble.signalTimeout, app.timeoutMenu), app.timeoutMenu)
            }
            card {
                toggle(t("wake_on_proximity"), #selector(AppDelegate.toggleWakeOnProximity))
                Divider()
                toggle(t("wake_without_unlocking"), #selector(AppDelegate.toggleWakeWithoutUnlocking))
                Divider()
                toggle(t("pause_now_playing"), #selector(AppDelegate.togglePauseNowPlaying))
                Divider()
                toggle(t("use_screensaver_to_lock"), #selector(AppDelegate.toggleUseScreensaver))
                Divider()
                toggle(t("sleep_display"), #selector(AppDelegate.toggleSleepDisplay))
            }
        }
    }

    private var settings: some View {
        VStack(spacing: 12) {
            card {
                toggle(t("passive_mode"), #selector(AppDelegate.togglePassiveMode))
                Divider()
                action(t("set_rssi_threshold"), "dot.radiowaves.left.and.right", "\(ble.thresholdRSSI) dBm",
                       app.setRSSIThreshold)
            }
            card {
                toggle(t("launch_at_login"), #selector(AppDelegate.toggleLaunchAtLogin))
                Divider()
                action(t("set_password"), "key", nil, app.askPassword)
                Divider()
                action(t("about"), "info.circle", nil, app.showAboutBox)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button { model.perform(app.lockNow) } label: {
                Label(t("lock_now"), systemImage: "lock.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            Button { model.perform { NSApp.terminate(nil) } } label: {
                Label(t("quit"), systemImage: "power").labelStyle(.iconOnly)
            }
            .help(t("quit"))
        }
        .controlSize(.large)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .padding(.horizontal, 13).padding(.vertical, 6)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.09)))
    }

    private var chevron: some View {
        Image(systemName: "chevron.up.chevron.down")
            .font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
    }

    private func threshold(_ value: Int, _ disabled: Int) -> String {
        value == disabled ? t("panel_off") : "\(value) dBm"
    }

    private func duration(_ value: Double, _ menu: NSMenu) -> String {
        menu.item(withTag: Int(value))?.title ?? "\(Int(value)) \(t("seconds"))"
    }

    private func toggle(_ title: String, _ action: Selector) -> some View {
        Toggle(isOn: model.binding(action)) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.switch).controlSize(.small).font(.body).frame(minHeight: 37)
        .accessibilityLabel(title)
    }

    private func choice(_ title: String, _ icon: String, _ value: String, _ menu: NSMenu) -> some View {
        row(title, icon, value, isMenu: true) { model.pick(menu) }
    }

    private func action(_ title: String, _ icon: String, _ value: String?, _ action: @escaping () -> Void) -> some View {
        row(title, icon, value, isMenu: false) { model.perform(action) }
    }

    private func row(_ title: String, _ icon: String, _ value: String?, isMenu: Bool,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundColor(.secondary).frame(width: 18)
                Text(title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let value = value {
                    Text(value).monospacedDigit().foregroundColor(.secondary).fixedSize()
                }
                if isMenu { chevron }
                else { Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary) }
            }
            .frame(minHeight: 38).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
