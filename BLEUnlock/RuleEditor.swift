import Cocoa
import SwiftUI
import Combine
import CoreBluetooth

extension AppDelegate {
    @objc func showRuleEditor() {
        guard #available(macOS 12, *) else { return }
        NSApp.activate(ignoringOtherApps: true)
        if let window = ruleWindow {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let editor = RuleEditorModel(app: self)
        let controller = NSHostingController(rootView: RuleEditor(model: editor))
        let window = NSWindow(contentViewController: controller)
        window.title = t("rule_title")
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.delegate = editor
        window.setContentSize(NSSize(width: 620, height: 540))
        window.center()
        ruleWindow = window
        ruleEditorChanged = { [weak editor] in editor?.refresh() }
        window.makeKeyAndOrderFront(nil)
    }
}

@available(macOS 12, *)
private final class RuleEditorModel: NSObject, ObservableObject, NSWindowDelegate {
    unowned let app: AppDelegate
    @Published var draft: DeviceRule
    @Published var names: [String: String]
    @Published var discovered: [UUID] = []
    private var choosing = false

    init(app: AppDelegate) {
        self.app = app
        var initialNames = app.ruleNames
        for uuid in app.monitoredIDs where initialNames[uuid.uuidString] == nil {
            initialNames[uuid.uuidString] = app.ble.name(for: uuid)
        }
        names = initialNames
        switch app.ble.rule {
        case .none: draft = .all([])
        case .device(let id): draft = .all([.device(id)])
        case .some(let group): draft = group
        }
        super.init()
    }

    func refresh() {
        if choosing {
            // Keep rows stationary during repeated advertisements.
            let current = Set(app.ble.devices.keys).union(app.monitoredIDs)
            let added = current.subtracting(discovered).sorted { $0.uuidString < $1.uuidString }
            discovered = discovered.filter(current.contains) + added
        } else {
            objectWillChange.send()
        }
    }

    func startChoosing() {
        choosing = true
        refresh()
        app.ble.startScanning()
    }

    func stopChoosing() {
        guard choosing else { return }
        choosing = false
        app.ble.stopScanning()
    }

    func windowWillClose(_ notification: Notification) {
        stopChoosing()
        app.ruleEditorChanged = nil
        app.ruleWindow = nil
    }

    func name(_ id: String) -> String {
        if let name = names[id], !name.isEmpty { return name }
        guard let uuid = UUID(uuidString: id) else { return t("rule_unnamed") }
        if names[id] != nil { return app.ble.name(for: uuid) ?? t("rule_unnamed") }
        return app.displayName(uuid)
    }

    var validationMessage: String? {
        let ids = draft.identifiers
        if Set(ids).count != ids.count { return t("rule_duplicate") }
        return draft.isValid ? nil : t("rule_empty")
    }

    func save() {
        guard draft.isValid else { return }
        let ids = draft.identifiers
        let rule = ids.count == 1 ? DeviceRule.device(ids[0]) : draft
        var savedNames: [String: String] = [:]
        for id in ids {
            if let uuid = UUID(uuidString: id) {
                savedNames[id] = names[id] ?? app.ble.name(for: uuid)
            }
        }
        if app.saveDeviceRule(rule, names: savedNames) { app.ruleWindow?.close() }
    }
}

@available(macOS 12, *)
private struct RuleEditor: View {
    @ObservedObject var model: RuleEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Label(t("rule_preview"), systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.subheadline.weight(.semibold)).foregroundColor(.secondary)
                if let message = model.validationMessage {
                    Text(message).foregroundColor(.secondary)
                } else {
                    let preview = model.draft.summary(all: t("rule_and"), any: t("rule_or"), label: model.name)
                    Text(preview).font(.system(size: 17, weight: .semibold))
                        .lineLimit(3).help(preview).textSelection(.enabled)
                }
                Text(t("rule_hint")).font(.callout).foregroundColor(.secondary)
            }
            .padding(18)
            Divider()
            ScrollView {
                RuleGroup(model: model, rule: model.draft, depth: 0,
                          replace: { model.draft = $0 }, remove: nil)
                    .padding(16)
            }
            .background(Color(nsColor: .underPageBackgroundColor))
            Divider()
            HStack(spacing: 10) {
                if model.app.invalidRule {
                    Text(t("rule_invalid")).font(.caption).foregroundColor(.orange)
                }
                Spacer()
                Button(t("cancel")) { model.app.ruleWindow?.close() }.keyboardShortcut(.cancelAction)
                Button(t("rule_save")) { model.save() }
                    .keyboardShortcut(.defaultAction).disabled(!model.draft.isValid)
            }
            .padding(16)
        }
        .frame(minWidth: 540, minHeight: 400)
    }
}

@available(macOS 12, *)
private struct RuleGroup: View {
    @ObservedObject var model: RuleEditorModel
    let rule: DeviceRule
    let depth: Int
    let replace: (DeviceRule) -> Void
    let remove: (() -> Void)?
    @State private var choosing = false

    private var children: [DeviceRule] {
        switch rule {
        case .all(let items), .any(let items): return items
        case .device: return []
        }
    }

    private var requireAll: Bool {
        if case .all = rule { return true }
        return false
    }

    private func update(_ items: [DeviceRule]) {
        replace(requireAll ? .all(items) : .any(items))
    }

    private func change(_ index: Int, to value: DeviceRule?) {
        var items = children
        if let value = value { items[index] = value } else { items.remove(at: index) }
        update(items)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "square.stack.3d.up").foregroundColor(.accentColor)
                Picker(t("rule_group"), selection: Binding(get: { requireAll }, set: {
                    replace($0 ? .all(children) : .any(children))
                })) {
                    Text(t("rule_all")).tag(true)
                    Text(t("rule_any")).tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 320)
                Spacer()
                if let remove = remove { removeButton(remove) }
            }
            ForEach(Array(children.enumerated()), id: \.offset) { index, child in
                if index > 0 {
                    HStack {
                        Divider().frame(height: 8)
                        Text(requireAll ? t("rule_and") : t("rule_or"))
                            .font(.caption.bold()).foregroundColor(.secondary)
                        Rectangle().fill(Color.secondary.opacity(0.18)).frame(height: 1)
                    }
                }
                if case .device(let id) = child {
                    deviceRow(id) { change(index, to: nil) }
                } else {
                    RuleGroup(model: model, rule: child, depth: depth + 1,
                              replace: { change(index, to: $0) }, remove: { change(index, to: nil) })
                }
            }
            HStack(spacing: 14) {
                Button { choosing = true } label: {
                    Label(t("rule_add_device"), systemImage: "plus.circle")
                }
                .popover(isPresented: $choosing, arrowEdge: .bottom) {
                    DeviceChoices(model: model) { id in
                        guard !model.draft.identifiers.contains(id.uuidString) else { return }
                        if model.names[id.uuidString] == nil {
                            model.names[id.uuidString] = model.app.ble.name(for: id)
                        }
                        update(children + [.device(id.uuidString)])
                        choosing = false
                    }
                }
                Button { update(children + [requireAll ? .any([]) : .all([])]) } label: {
                    Label(t("rule_add_group"), systemImage: "plus.square.on.square")
                }
            }
            .buttonStyle(.link)
        }
        .padding(depth < 3 ? 14 : 5)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(depth == 0 ? 0.16 : 0.4)))
    }

    private func deviceRow(_ id: String, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "antenna.radiowaves.left.and.right").foregroundColor(.secondary)
            TextField(model.name(id), text: Binding(
                get: { model.names[id] ?? "" }, set: { model.names[id] = $0 }
            )).accessibilityLabel(t("device"))
            if let uuid = UUID(uuidString: id) {
                Text(verbatim: String(uuid.uuidString.suffix(4))).font(.caption.monospaced())
                    .foregroundColor(.secondary)
                if let value = model.app.ble.reading(for: uuid) ?? model.app.ble.devices[uuid]?.rssi {
                    Text(verbatim: "\(value) dBm").font(.callout.monospacedDigit()).fixedSize()
                }
            }
            removeButton(remove)
        }
        .padding(.vertical, 3)
    }

    private func removeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "minus.circle").foregroundColor(.secondary)
        }
        .buttonStyle(.plain).help(t("rule_remove")).accessibilityLabel(t("rule_remove"))
    }
}

@available(macOS 12, *)
private struct DeviceChoices: View {
    @ObservedObject var model: RuleEditorModel
    let insert: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(t("rule_devices")).font(.headline)
                Spacer()
                if model.app.ble.centralMgr.state == .poweredOn {
                    ProgressView().controlSize(.small)
                    Text(t("scanning")).foregroundColor(.secondary)
                } else {
                    Text(t("panel_bluetooth")).foregroundColor(.orange)
                }
            }
            Divider()
            let selected = Set(model.draft.identifiers)
            if model.discovered.allSatisfy({ selected.contains($0.uuidString) }) {
                Text(t("rule_no_devices")).foregroundColor(.secondary)
            }
            ScrollView {
                VStack(spacing: 5) {
                    ForEach(model.discovered, id: \.self) { id in
                        let added = selected.contains(id.uuidString)
                        Button { insert(id) } label: {
                            HStack {
                                Image(systemName: added ? "checkmark.circle.fill" : "plus.circle")
                                    .foregroundColor(added ? .secondary : .accentColor)
                                Text(model.name(id.uuidString)).lineLimit(1).truncationMode(.middle)
                                Text(verbatim: String(id.uuidString.suffix(4))).font(.caption.monospaced())
                                    .foregroundColor(.secondary)
                                Spacer(minLength: 6)
                                if added {
                                    Text(t("rule_already_added")).font(.caption)
                                } else if let value = model.app.ble.devices[id]?.rssi {
                                    Text(verbatim: "\(value) dBm").monospacedDigit().fixedSize()
                                }
                            }
                            .padding(9).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(added)
                    }
                }
            }
        }
        .padding(14).frame(width: 364, height: 280)
        .onAppear { model.startChoosing() }
        .onDisappear { model.stopChoosing() }
    }
}
