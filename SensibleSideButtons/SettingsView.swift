//
//  SettingsView.swift
//  SaneSideButtons
//

import AppKit
import SwiftUI

struct AppGroup: Identifiable {
    var bundleID: String?
    var name: String
    var ruleIDs: [ButtonRule.ID]

    var id: String { self.bundleID ?? "" }
}

@available(macOS 13.0, *)
@MainActor
final class MappingsModel: ObservableObject {
    @Published var rules: [ButtonRule] = ButtonMapper.shared.buttonRules() {
        didSet { ButtonMapper.shared.setButtonRules(self.rules) }
    }

    /// The rule that is waiting for a mouse button press.
    @Published var detectingID: ButtonRule.ID?

    /// Adds a blank rule for an app (`nil` for all apps). Its button is detected when the user asks for it.
    func addRule(bundleID: String?, appName: String?) {
        self.rules.append(ButtonRule(bundleID: bundleID, appName: appName, button: nil, action: .swipeBack))
    }

    /// The rules grouped by app: all apps first, then the apps by name.
    var groups: [AppGroup] {
        var groups: [AppGroup] = []
        for rule in self.rules {
            if let index = groups.firstIndex(where: { $0.bundleID == rule.bundleID }) {
                groups[index].ruleIDs.append(rule.id)
            } else {
                groups.append(AppGroup(bundleID: rule.bundleID, name: rule.appName ?? rule.bundleID ?? "All Apps", ruleIDs: [rule.id]))
            }
        }
        let buttons = Dictionary(uniqueKeysWithValues: self.rules.map { ($0.id, $0.button ?? Int.max) })
        for index in groups.indices {
            groups[index].ruleIDs.sort { (buttons[$0] ?? Int.max) < (buttons[$1] ?? Int.max) }
        }
        return groups.sorted {
            if ($0.bundleID == nil) != ($1.bundleID == nil) { return $0.bundleID == nil }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    func binding(for id: ButtonRule.ID) -> Binding<ButtonRule> {
        Binding {
            self.rules.first { $0.id == id } ?? ButtonRule(button: nil, action: .passthrough)
        } set: { newValue in
            guard let index = self.rules.firstIndex(where: { $0.id == id }) else { return }
            self.rules[index] = newValue
        }
    }

    func detectButton(for id: ButtonRule.ID) {
        if self.detectingID == id {
            self.stopDetecting()
            return
        }
        self.detectingID = id
        ButtonMapper.shared.beginButtonCapture { [weak self] number in
            Task { @MainActor in
                guard let self, let id = self.detectingID,
                      let index = self.rules.firstIndex(where: { $0.id == id }) else { return }
                self.detectingID = nil
                self.assign(number, toRuleAt: index)
            }
        }
    }

    /// Sets a rule's button, unless the same app already has a rule for that button.
    private func assign(_ number: Int, toRuleAt index: Int) {
        let rule = self.rules[index]
        if let existing = self.rules.first(where: { $0.id != rule.id && $0.button == number && $0.bundleID == rule.bundleID }) {
            let appName = existing.bundleID == nil ? "All Apps" : (existing.appName ?? existing.bundleID ?? "this app")
            NSApplication.shared.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "\(ButtonRule.buttonName(number)) already has a mapping for \(appName)"
            alert.informativeText = "Each button can only be mapped once per app. Change the existing mapping, or choose a different button."
            alert.runModal()
            return
        }
        self.rules[index].button = number
    }

    func stopDetecting() {
        ButtonMapper.shared.cancelButtonCapture()
        self.detectingID = nil
    }

    func remove(_ id: ButtonRule.ID) {
        if self.detectingID == id { self.stopDetecting() }
        self.rules.removeAll { $0.id == id }
    }
}

@available(macOS 13.0, *)
struct SettingsView: View {
    @StateObject private var model = MappingsModel()
    @State private var isTapRunning = ButtonMapper.shared.tapStatus?() ?? false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !self.isTapRunning {
                Label("Mouse buttons can't be detected yet. Allow SensibleSideButtons in Privacy & Security › Accessibility, then relaunch it.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
            }
            Text("Button Mappings")
                .font(.title2)
                .fontWeight(.medium)
            Text("Choose what each mouse button does, in all apps or in a single app. A rule for an app wins over a rule for all apps. Buttons 4 and 5 keep their normal back and forward behavior unless you add a rule for them.")
                .font(.callout)
                .foregroundStyle(.secondary)

            List {
                ForEach(self.model.groups) { group in
                    Section {
                        ForEach(group.ruleIDs, id: \.self) { id in
                            RuleRow(rule: self.model.binding(for: id), isDetecting: self.model.detectingID == id) {
                                self.model.detectButton(for: id)
                            } onDelete: {
                                self.model.remove(id)
                            }
                        }
                    } header: {
                        HStack {
                            Text(group.name).font(.headline)
                            Spacer()
                            Button {
                                self.model.addRule(bundleID: group.bundleID, appName: group.bundleID == nil ? nil : group.name)
                            } label: {
                                Image(systemName: "plus")
                            }
                            .buttonStyle(.borderless)
                            .help("Add a mapping for \(group.name)")
                        }
                    }
                }
            }
            .listStyle(.bordered)
            .frame(minHeight: 220)

            HStack {
                AddMappingMenu { bundleID, appName in
                    self.model.addRule(bundleID: bundleID, appName: appName)
                }
                Spacer()
                Button("Remove All Mappings") {
                    self.model.stopDetecting()
                    self.model.rules = []
                }
            }
        }
        .padding(20)
        .frame(minWidth: 600, idealWidth: 720, maxWidth: .infinity, minHeight: 320, idealHeight: 420, maxHeight: .infinity)
        .onDisappear { self.model.stopDetecting() }
        .onReceive(self.timer) { _ in
            // Retry in case the permissions were granted after launch.
            if !self.isTapRunning { ButtonMapper.shared.tapRetry?() }
            self.isTapRunning = ButtonMapper.shared.tapStatus?() ?? false
        }
    }
}

@available(macOS 13.0, *)
private struct RuleRow: View {
    @Binding var rule: ButtonRule
    let isDetecting: Bool
    let onDetect: () -> Void
    let onDelete: () -> Void

    /// The width of the button column, so the rows line up.
    private static let controlWidth: CGFloat = 190

    var body: some View {
        HStack(spacing: 6) {
            Button(action: self.onDetect) {
                Group {
                    if self.isDetecting {
                        Text("Press a mouse button…")
                    } else if let button = rule.button {
                        Text(ButtonRule.buttonName(button))
                    } else {
                        Text("Detect Button…")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 4)
            }
            .frame(width: Self.controlWidth)

            Image(systemName: "arrow.right").foregroundStyle(.secondary)

            Picker("", selection: self.actionKind) {
                Text("Do Nothing").tag(ActionKind.passthrough)
                Text("Swipe Back").tag(ActionKind.swipeBack)
                Text("Swipe Forward").tag(ActionKind.swipeForward)
                Text("Scroll by Moving").tag(ActionKind.scroll)
                Text("Key Combo").tag(ActionKind.keyCombo)
            }
            .labelsHidden()
            // A menu picker doesn't stretch, so let it take its natural width (set by its longest item).
            .fixedSize()

            if case let .keyCombo(_, _, display) = rule.action {
                ShortcutRecorder(display: display) { self.rule.action = $0 }
                    .frame(width: 100)
            }

            Spacer(minLength: 0)
            Button(role: .destructive, action: self.onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
        }
        .controlSize(.small)
        .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
    }

    private enum ActionKind: Hashable {
        case passthrough, swipeBack, swipeForward, scroll, keyCombo
    }

    private var actionKind: Binding<ActionKind> {
        Binding {
            switch self.rule.action {
            case .passthrough: .passthrough
            case .swipeBack: .swipeBack
            case .swipeForward: .swipeForward
            case .scroll: .scroll
            case .keyCombo: .keyCombo
            }
        } set: { kind in
            switch kind {
            case .passthrough: self.rule.action = .passthrough
            case .swipeBack: self.rule.action = .swipeBack
            case .swipeForward: self.rule.action = .swipeForward
            case .scroll: self.rule.action = .scroll
            case .keyCombo:
                if case .keyCombo = self.rule.action { return }
                self.rule.action = .keyCombo(keyCode: 0, modifiers: 0, display: "")
            }
        }
    }
}

/// A menu of apps that adds a new mapping for the one you pick.
@available(macOS 13.0, *)
private struct AddMappingMenu: View {
    let onPick: (_ bundleID: String?, _ appName: String?) -> Void

    var body: some View {
        Menu("Add Mapping") {
            Button("All Apps") { self.onPick(nil, nil) }
            Divider()
            ForEach(self.runningApps, id: \.bundleIdentifier) { app in
                Button(app.localizedName ?? app.bundleIdentifier ?? "") {
                    self.onPick(app.bundleIdentifier, app.localizedName)
                }
            }
            Divider()
            Button("Choose App…") { self.chooseApp() }
        }
        .fixedSize()
    }

    private var runningApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
            .sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier else { return }
        let name = FileManager.default.displayName(atPath: url.path(percentEncoded: false))
            .replacingOccurrences(of: ".app", with: "")
        self.onPick(identifier, name)
    }
}

/// A button that records the next key combo while it is active.
@available(macOS 13.0, *)
private struct ShortcutRecorder: View {
    let display: String
    let onRecord: (ButtonAction) -> Void

    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            self.isRecording ? self.stop() : self.start()
        } label: {
            Group {
                if self.isRecording {
                    Text("Press keys…")
                } else if self.display.isEmpty {
                    Text("Record Shortcut")
                } else {
                    Text(self.display)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .onDisappear { self.stop() }
    }

    private func start() {
        self.isRecording = true
        self.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Escape on its own cancels the recording.
            if event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
                self.stop()
                return nil
            }
            if let action = ButtonAction(event: event) {
                self.onRecord(action)
                self.stop()
            }
            return nil
        }
    }

    private func stop() {
        self.isRecording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        self.monitor = nil
    }
}

@available(macOS 13.0, *)
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    func show() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        if self.window == nil {
            let window = NSWindow(
                contentRect: NSRect(),
                styleMask: [.closable, .titled, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Button Mappings"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView())
            window.setContentSize(NSSize(width: 720, height: 420))
            window.contentMinSize = NSSize(width: 600, height: 320)
            window.center()
            window.setFrameAutosaveName("ButtonMappings")
            self.window = window
        }
        self.window?.makeKeyAndOrderFront(nil)
    }
}
