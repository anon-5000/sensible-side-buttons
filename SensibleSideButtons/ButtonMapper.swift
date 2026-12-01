//
//  ButtonMapper.swift
//  SensibleSideButtons
//
//  Per-app mouse button mappings. The event tap in AppDelegate.m asks `ButtonMapper` what to do with a button.
//

import AppKit

/// What the event tap should do with a mouse button event.
@objc enum MappingResult: Int {
    /// No rule applies: fall back to the built-in back/forward handling.
    case none
    /// Let the event through untouched.
    case passThrough
    /// Swallow the event (the mapped action was already performed, or it is the other half of a click).
    case swallow
    case swipeBack
    case swipeForward
}

/// What happens when a mapped mouse button is pressed.
enum ButtonAction: Codable, Equatable {
    /// Leave the button alone and let the click through to the app.
    case passthrough
    /// Simulate a two-finger swipe to go back.
    case swipeBack
    /// Simulate a two-finger swipe to go forward.
    case swipeForward
    /// Autoscroll: moving the mouse away from where the button was pressed scrolls in that direction.
    case scroll
    /// Send a keyboard shortcut. `display` is only used for showing it in the UI.
    case keyCombo(keyCode: UInt16, modifiers: UInt64, display: String)
}

/// Maps one mouse button to an action, either in a single app or in all apps.
struct ButtonRule: Codable, Identifiable, Equatable {
    var id = UUID()
    /// `nil` applies to all apps. An app specific rule wins over an all apps rule.
    var bundleID: String?
    var appName: String?
    /// `CGEvent` button number (2 = wheel click, 3 = back, 4 = forward, ...). `nil` until it has been detected.
    var button: Int?
    var action: ButtonAction

    /// The raw `CGEvent` button number, as detected, with what that button usually is on a mouse.
    static func buttonName(_ number: Int) -> String {
        switch number {
        case 2: return "Button 2 (Wheel Click)"
        case 3: return "Button 3 (Back)"
        case 4: return "Button 4 (Forward)"
        case 5: return "Button 5 (Thumb / Gesture)"
        default: return "Button \(number) (Extra)"
        }
    }
}

extension ButtonAction {
    static let shortcutModifierMask: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate, .maskControl]

    /// Builds a key combo from a key down event, or `nil` if it has no usable key.
    init?(event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
            .intersection(Self.shortcutModifierMask)
        var display = ""
        if flags.contains(.maskControl) { display += "⌃" }
        if flags.contains(.maskAlternate) { display += "⌥" }
        if flags.contains(.maskShift) { display += "⇧" }
        if flags.contains(.maskCommand) { display += "⌘" }
        display += Self.keyName(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers)
        self = .keyCombo(keyCode: event.keyCode, modifiers: flags.rawValue, display: display)
    }

    private static func keyName(keyCode: UInt16, characters: String?) -> String {
        let special: [UInt16: String] = [
            36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 71: "⌧", 76: "⌅", 115: "↖", 116: "⇞",
            117: "⌦", 119: "↘", 121: "⇟", 123: "←", 124: "→", 125: "↓", 126: "↑",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12"
        ]
        if let name = special[keyCode] { return name }
        return characters?.uppercased() ?? "Key \(keyCode)"
    }
}

@objc final class ButtonMapper: NSObject, @unchecked Sendable {
    @objc static let shared = ButtonMapper()

    private static let rulesKey = "SBFButtonRules"

    private let lock = NSLock()
    private var rules: [ButtonRule]
    private let autoScroller = AutoScroller()

    /// Called with the number of the next pressed button instead of handling it, while detecting a button.
    private var captureHandler: ((Int) -> Void)?

    /// The button whose mouse up event still has to be swallowed after it was captured.
    private var capturedButton: Int?

    /// Set by the app delegate: whether the event tap is currently running.
    @objc var tapStatus: (() -> Bool)?

    /// Set by the app delegate: tries to start the event tap again.
    @objc var tapRetry: (() -> Void)?

    private override init() {
        if let data = UserDefaults.standard.data(forKey: Self.rulesKey),
           let rules = try? JSONDecoder().decode([ButtonRule].self, from: data) {
            self.rules = rules
        } else {
            self.rules = []
        }
        super.init()
    }

    // MARK: - Rules

    func buttonRules() -> [ButtonRule] {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.rules
    }

    func setButtonRules(_ newRules: [ButtonRule]) {
        self.lock.lock()
        self.rules = newRules
        self.lock.unlock()
        UserDefaults.standard.set(try? JSONEncoder().encode(newRules), forKey: Self.rulesKey)
    }

    // MARK: - Detecting buttons

    /// Passes the number of the next pressed mouse button to `handler` and swallows that click.
    func beginButtonCapture(_ handler: @escaping (Int) -> Void) {
        self.lock.lock()
        self.captureHandler = handler
        self.lock.unlock()
    }

    func cancelButtonCapture() {
        self.lock.lock()
        self.captureHandler = nil
        self.lock.unlock()
    }

    // MARK: - Event tap

    /// Called by the event tap for every other mouse button event.
    @objc func result(forButton number: Int, isDown: Bool, triggerOnMouseDown: Bool) -> MappingResult {
        self.lock.lock()
        let handler = isDown ? self.captureHandler : nil
        if handler != nil {
            self.captureHandler = nil
            self.capturedButton = number
        }
        let wasCaptured = !isDown && self.capturedButton == number
        if wasCaptured { self.capturedButton = nil }
        self.lock.unlock()

        if let handler {
            handler(number)
            return .swallow
        }
        if wasCaptured { return .swallow }

        guard let action = self.action(forButton: number) else { return .none }
        if action == .passthrough { return .passThrough }

        if action == .scroll {
            if isDown {
                self.autoScroller.buttonDown()
            } else {
                self.autoScroller.buttonUp()
            }
            return .swallow
        }

        // Both halves of a click are swallowed, but the action only runs on one of them.
        guard isDown == triggerOnMouseDown else { return .swallow }

        switch action {
        case .passthrough, .scroll:
            return .passThrough
        case .swipeBack:
            return .swipeBack
        case .swipeForward:
            return .swipeForward
        case let .keyCombo(keyCode, modifiers, _):
            Self.postKeyCombo(keyCode: keyCode, modifiers: modifiers)
            return .swallow
        }
    }

    private func action(forButton number: Int) -> ButtonAction? {
        let frontAppBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        self.lock.lock()
        defer { self.lock.unlock() }
        let buttonRules = self.rules.filter { $0.button == number }
        let appRule = buttonRules.first { $0.bundleID != nil && $0.bundleID == frontAppBundleID }
        return (appRule ?? buttonRules.first { $0.bundleID == nil })?.action
    }

    private static func postKeyCombo(keyCode: UInt16, modifiers: UInt64) {
        let flags = CGEventFlags(rawValue: modifiers)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: keyDown)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Settings window

    @MainActor @objc static func showSettings() {
        if #available(macOS 13.0, *) {
            SettingsWindowController.shared.show()
        }
    }
}

/// Scrolls the view under the cursor while active, in the direction and at the speed given by how far the mouse is
/// from where scrolling started. Tap the button to start and tap again to stop, or hold it and let go to stop.
/// Only used from the main thread, where the event tap runs.
final class AutoScroller: NSObject, @unchecked Sendable {
    private static let tick: TimeInterval = 1.0 / 60.0
    /// Holding the button longer than this makes it stop when released, instead of staying on.
    private static let holdThreshold: TimeInterval = 0.3
    private static let deadZone: CGFloat = 12
    /// Pixels per tick for every point of distance beyond the dead zone.
    private static let gain: CGFloat = 0.12
    private static let maxSpeed: CGFloat = 60

    private var timer: Timer?
    private var anchor = NSPoint.zero
    private var pressedAt = Date()

    private var isActive: Bool { self.timer != nil }

    func buttonDown() {
        if self.isActive {
            self.stop()
            return
        }
        self.anchor = NSEvent.mouseLocation
        self.pressedAt = Date()
        let timer = Timer(timeInterval: Self.tick, target: self, selector: #selector(self.step), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func buttonUp() {
        if self.isActive, Date().timeIntervalSince(self.pressedAt) > Self.holdThreshold {
            self.stop()
        }
    }

    private func stop() {
        self.timer?.invalidate()
        self.timer = nil
    }

    @objc private func step() {
        // A left or right click ends scrolling.
        if NSEvent.pressedMouseButtons & 0b11 != 0 {
            self.stop()
            return
        }

        let location = NSEvent.mouseLocation
        let dx = Self.speed(for: location.x - self.anchor.x)
        let dy = Self.speed(for: location.y - self.anchor.y)
        guard dx != 0 || dy != 0 else { return }

        // Screen y grows upwards, like scroll wheel y: moving the mouse up scrolls up. Moving right shows content
        // further right, which is a negative horizontal wheel value.
        if #available(macOS 10.13, *) {
            let event = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 2,
                wheel1: Int32(dy.rounded()),
                wheel2: Int32((-dx).rounded()),
                wheel3: 0
            )
            event?.post(tap: .cghidEventTap)
        }
    }

    private static func speed(for distance: CGFloat) -> CGFloat {
        let beyond = abs(distance) - Self.deadZone
        guard beyond > 0 else { return 0 }
        return min(beyond * Self.gain, Self.maxSpeed) * (distance < 0 ? -1 : 1)
    }
}
